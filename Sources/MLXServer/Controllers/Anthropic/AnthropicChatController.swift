import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct AnthropicChatController: Sendable {
    private let modelResolver: ModelResolver
    private let lifecycleManager: ModelLifecycleManager
    private let storagePoolManager: StoragePoolManager
    private let requestLogRepository: RequestLogRepository
    private let engine: any InferenceEngine
    private let requestQueue: InferenceRequestQueue
    private let toolBridge: ToolBridgeCoordinator
    private let modelProfileRepository: ModelProfileRepository?
    private let resourceMonitor: SystemResourceMonitor?
    private let toolCallAuditRepository: ToolCallAuditRepository?
    private let trafficInspectorStore: TrafficInspectorStore?
    private let diskKVCacheManager: DiskKVCacheManager?
    private let isPrivacyModeEnabled: @Sendable () -> Bool

    public init(
        modelResolver: ModelResolver,
        lifecycleManager: ModelLifecycleManager,
        storagePoolManager: StoragePoolManager,
        requestLogRepository: RequestLogRepository,
        engine: any InferenceEngine,
        requestQueue: InferenceRequestQueue,
        toolBridge: ToolBridgeCoordinator = ToolBridgeCoordinator(),
        modelProfileRepository: ModelProfileRepository? = nil,
        resourceMonitor: SystemResourceMonitor? = nil,
        toolCallAuditRepository: ToolCallAuditRepository? = nil,
        trafficInspectorStore: TrafficInspectorStore? = nil,
        diskKVCacheManager: DiskKVCacheManager? = nil,
        isPrivacyModeEnabled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.modelResolver = modelResolver
        self.lifecycleManager = lifecycleManager
        self.storagePoolManager = storagePoolManager
        self.requestLogRepository = requestLogRepository
        self.engine = engine
        self.requestQueue = requestQueue
        self.toolBridge = toolBridge
        self.modelProfileRepository = modelProfileRepository
        self.resourceMonitor = resourceMonitor
        self.toolCallAuditRepository = toolCallAuditRepository
        self.trafficInspectorStore = trafficInspectorStore
        self.diskKVCacheManager = diskKVCacheManager
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func handleMessages(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let chatRequest = try JSONDecoder().decode(AnthropicMessageRequest.self, from: buffer)
        let isStreaming = chatRequest.stream ?? false

        context.traceCollector?.updateMetadata(
            model: chatRequest.model,
            isStreaming: isStreaming
        )

        let resolved = try await modelResolver.resolve(modelName: chatRequest.model)
        context.traceCollector?.updateMetadata(
            model: chatRequest.model,
            resolvedModel: resolved.targetModelId,
            routingAlias: resolved.matchedAlias,
            usedFallbackModel: resolved.usedFallback
        )

        let ticket = try await requestQueue.acquire()
        let queueMs = max(0.0, Date().timeIntervalSince(context.requestStartTime) * 1000.0)

        do {
            try await ensureModelLoaded(resolved: resolved)

            let resolvedSettings = await ModelProfileResolver.resolveParameters(
                targetModelId: resolved.targetModelId,
                profileRepository: modelProfileRepository,
                routeContextLength: resolved.contextLength,
                temperature: chatRequest.temperature.map { Float($0) } ?? resolved.profileOverride?.temperature,
                topP: chatRequest.topP.map { Float($0) } ?? resolved.profileOverride?.topP,
                maxTokens: chatRequest.maxTokens ?? resolved.profileOverride?.maxTokens,
                stopSequences: chatRequest.stopSequences
            )

            var canonicalMessages: [CanonicalChatMessage] = []
            if let system = chatRequest.system {
                let systemText = system.stringValue
                if !systemText.isEmpty {
                    canonicalMessages.append(CanonicalChatMessage(role: "system", content: systemText))
                }
            } else if let defaultSys = resolved.profileOverride?.systemPrompt ?? resolvedSettings.systemPrompt, !defaultSys.isEmpty {
                canonicalMessages.append(CanonicalChatMessage(role: "system", content: defaultSys))
            }
            for msg in chatRequest.messages {
                canonicalMessages.append(contentsOf: msg.toCanonicalMessages())
            }
            let totalImages = canonicalMessages.reduce(0) { $0 + ($1.images?.count ?? 0) }
            guard totalImages <= ImageAttachment.maxImageCount else {
                await requestQueue.release(ticket)
                throw HTTPError(.badRequest, message: "Maximum \(ImageAttachment.maxImageCount) images allowed per request.")
            }

            let canonicalTools = (chatRequest.tools ?? []).map { $0.toCanonical() }
            let canonicalChoice = chatRequest.toolChoice?.toCanonical() ?? .auto

            let prepared = await toolBridge.prepare(
                messages: canonicalMessages,
                tools: canonicalTools,
                toolChoice: canonicalChoice,
                targetModelId: resolved.targetModelId,
                storagePoolManager: storagePoolManager
            )

            let promptTokensCount = max(1, prepared.fallbackPrompt.utf8.count / 4)
            var parameters = resolvedSettings.parameters
            let requestedCacheControl = chatRequest.hasEphemeralCacheControl()
            if requestedCacheControl {
                parameters.cacheControlEnabled = true
                parameters.promptCachingEnabled = true
            }
            if parameters.promptCachingEnabled, let diskManager = diskKVCacheManager {
                parameters.diskCacheDir = try? await diskManager.resolveCacheDirectoryURL().path
            }
            parameters = parameters.sanitized()

            if isStreaming {
                return try await handleStreamingMessages(
                    ticket: ticket,
                    requestedModel: chatRequest.model,
                    resolved: resolved,
                    prepared: prepared,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: parameters,
                    context: context
                )
            } else {
                return try await handleNonStreamingMessages(
                    ticket: ticket,
                    resolved: resolved,
                    prepared: prepared,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: parameters,
                    context: context
                )
            }
        } catch {
            await requestQueue.release(ticket)
            throw error
        }
    }

    private func handleNonStreamingMessages(
        ticket: InferenceRequestQueue.Ticket,
        resolved: ResolvedModel,
        prepared: PreparedToolBridge,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        context: MLXRequestContext
    ) async throws -> Response {
        let startTime = context.requestStartTime
        var firstTokenTime: Date?
        var ttftMs: Double = 0.0
        var completionTokensCount = 0
        var actualPromptTokens: Int?
        var actualCompletionTokens: Int?
        var actualPromptEvalTps: Double?
        var actualGenerationTps: Double?
        var actualCachedPromptTokens: Int = 0
        var actualCacheCreationTokens: Int = 0
        var actualCacheReadTokens: Int = 0
        var actualPeakMemoryBytes: Int64 = 0
        var accumulatedText = ""
        var accumulatedReasoning = ""
        var collectedToolCalls: [(call: CanonicalToolCall, wasRepaired: Bool)] = []
        let parser = prepared.makeStreamParser()
        let messageId = "msg_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))"

        try await lifecycleManager.beginInference()

        do {
            let stream = engine.generate(
                prompt: prepared.fallbackPrompt,
                messages: prepared.ipcMessages,
                tools: prepared.nativeTools,
                parameters: parameters
            )
            for try await token in stream {
                if firstTokenTime == nil {
                    let now = Date()
                    firstTokenTime = now
                    ttftMs = token.ttftMs ?? (now.timeIntervalSince(startTime) * 1000.0)
                }
                if !token.text.isEmpty {
                    completionTokensCount += 1
                }
                if let pt = token.promptTokens, pt > 0 { actualPromptTokens = pt }
                if let ct = token.completionTokens, ct > 0 { actualCompletionTokens = ct }
                if let ptps = token.promptEvalTps, ptps > 0 { actualPromptEvalTps = ptps }
                if let gtps = token.generationTps, gtps > 0 { actualGenerationTps = gtps }
                if let cached = token.cachedPromptTokens, cached > 0 { actualCachedPromptTokens = cached }
                if let created = token.cacheCreationInputTokens, created > 0 { actualCacheCreationTokens = created }
                if let read = token.cacheReadInputTokens, read > 0 { actualCacheReadTokens = read }
                if let mem = token.peakMemoryBytes, mem > actualPeakMemoryBytes { actualPeakMemoryBytes = mem }
                for event in parser.processChunk(token.text) {
                    switch event {
                    case .text(let t):
                        accumulatedText += t
                    case .toolCall(let call, let wasRepaired):
                        collectedToolCalls.append((call: call, wasRepaired: wasRepaired))
                    case .reasoning(let r):
                        accumulatedReasoning += r
                    }
                }
            }

            for event in parser.finish() {
                switch event {
                case .text(let t):
                    accumulatedText += t
                case .toolCall(let call, let wasRepaired):
                    collectedToolCalls.append((call: call, wasRepaired: wasRepaired))
                case .reasoning(let r):
                    accumulatedReasoning += r
                }
            }

            let endTime = Date()
            let totalDurationMs = endTime.timeIntervalSince(startTime) * 1000.0
            let effectivePromptTokens = actualPromptTokens ?? promptTokensCount
            let effectiveCompletionTokens = actualCompletionTokens ?? completionTokensCount
            let genDurationSec = max(0.001, endTime.timeIntervalSince(firstTokenTime ?? endTime))
            let tps = actualGenerationTps ?? (effectiveCompletionTokens > 0 ? Double(effectiveCompletionTokens) / genDurationSec : 0.0)
            let prefillMs: Double = {
                if let ptps = actualPromptEvalTps, ptps > 0, effectivePromptTokens > 0 {
                    return (Double(effectivePromptTokens) / ptps) * 1000.0
                }
                return max(0.0, ttftMs - queueMs)
            }()
            let decodeMs = firstTokenTime.map { max(0.0, endTime.timeIntervalSince($0) * 1000.0) } ?? 0.0
            let cacheHitRatio = effectivePromptTokens > 0
                ? min(1.0, Double(actualCachedPromptTokens) / Double(effectivePromptTokens))
                : 0.0
            let effectivePeakMemory = actualPeakMemoryBytes > 0
                ? actualPeakMemoryBytes
                : Int64(resourceMonitor?.currentMetrics().appAllocatedMemoryBytes ?? 0)

            await lifecycleManager.finishInference()
            await lifecycleManager.touchActive()
            await requestQueue.release(ticket)

            try? await requestLogRepository.logRequest(
                modelId: resolved.targetModelId,
                clientApp: context.clientApp,
                promptTokens: effectivePromptTokens,
                completionTokens: effectiveCompletionTokens,
                ttftMs: ttftMs,
                generationTps: tps,
                totalDurationMs: totalDurationMs,
                peakMemoryBytes: effectivePeakMemory,
                engineType: engine.engineType.rawValue
            )

            context.traceCollector?.setTimings(
                TrafficTimings(
                    queueMs: queueMs,
                    prefillMs: prefillMs,
                    decodeMs: decodeMs,
                    ttftMs: ttftMs,
                    totalMs: totalDurationMs,
                    cacheHitRatio: cacheHitRatio,
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    cachedPromptTokens: actualCachedPromptTokens
                )
            )
            context.traceCollector?.setToolBridge(prepared.buildToolBridgeTrace(parser: parser))

            if !collectedToolCalls.isEmpty && !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                for item in collectedToolCalls {
                    try? await auditRepo.record(
                        clientApp: context.clientApp,
                        modelId: resolved.targetModelId,
                        protocolType: "anthropic",
                        toolName: item.call.name,
                        arguments: item.call.argumentsJSON,
                        wasRepaired: item.wasRepaired,
                        durationMs: totalDurationMs
                    )
                }
            }

            var contentBlocks: [AnthropicResponseContentBlock] = []
            if !accumulatedReasoning.isEmpty {
                contentBlocks.append(AnthropicResponseContentBlock(thinking: accumulatedReasoning))
            }
            if !accumulatedText.isEmpty {
                contentBlocks.append(AnthropicResponseContentBlock(text: accumulatedText))
            }
            for item in collectedToolCalls {
                contentBlocks.append(
                    AnthropicResponseContentBlock(
                        id: normalizeAnthropicToolUseId(item.call.id),
                        name: item.call.name,
                        input: item.call.resolvedArgumentsObject()
                    )
                )
            }
            if contentBlocks.isEmpty {
                contentBlocks.append(AnthropicResponseContentBlock(text: ""))
            }

            let stopReason = collectedToolCalls.isEmpty ? "end_turn" : "tool_use"

            let responseDTO = AnthropicMessageResponse(
                id: messageId,
                type: "message",
                role: "assistant",
                model: resolved.targetModelId,
                content: contentBlocks,
                stopReason: stopReason,
                stopSequence: nil,
                usage: AnthropicUsage(
                    inputTokens: effectivePromptTokens,
                    outputTokens: effectiveCompletionTokens,
                    cacheCreationInputTokens: (parameters.cacheControlEnabled || actualCacheCreationTokens > 0) ? actualCacheCreationTokens : nil,
                    cacheReadInputTokens: (parameters.cacheControlEnabled || actualCacheReadTokens > 0 || actualCachedPromptTokens > 0) ? max(actualCacheReadTokens, actualCachedPromptTokens) : nil
                )
            )

            let data = try JSONEncoder().encode(responseDTO)
            var responseBuffer = ByteBufferAllocator().buffer(capacity: data.count)
            responseBuffer.writeBytes(data)

            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: responseBuffer))
        } catch {
            await engine.abortGeneration()
            await lifecycleManager.finishInference()
            await requestQueue.release(ticket)

            let endTime = Date()
            let totalDurationMs = endTime.timeIntervalSince(startTime) * 1000.0
            let effectivePromptTokens = actualPromptTokens ?? promptTokensCount
            let effectiveCompletionTokens = actualCompletionTokens ?? completionTokensCount
            let genDurationSec = max(0.001, endTime.timeIntervalSince(firstTokenTime ?? endTime))
            let tps = actualGenerationTps ?? (effectiveCompletionTokens > 0 ? Double(effectiveCompletionTokens) / genDurationSec : 0.0)
            let effectivePeakMemory = actualPeakMemoryBytes > 0
                ? actualPeakMemoryBytes
                : Int64(resourceMonitor?.currentMetrics().appAllocatedMemoryBytes ?? 0)

            try? await requestLogRepository.logRequest(
                modelId: resolved.targetModelId,
                clientApp: context.clientApp,
                promptTokens: effectivePromptTokens,
                completionTokens: effectiveCompletionTokens,
                ttftMs: ttftMs,
                generationTps: tps,
                totalDurationMs: totalDurationMs,
                peakMemoryBytes: effectivePeakMemory,
                engineType: engine.engineType.rawValue
            )

            throw error
        }
    }

    private func handleStreamingMessages(
        ticket: InferenceRequestQueue.Ticket,
        requestedModel: String,
        resolved: ResolvedModel,
        prepared: PreparedToolBridge,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        context: MLXRequestContext
    ) async throws -> Response {
        let messageId = "msg_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))"
        let startTime = context.requestStartTime
        let engine = self.engine
        let lifecycleManager = self.lifecycleManager
        let requestLogRepository = self.requestLogRepository
        let requestQueue = self.requestQueue
        let clientApp = context.clientApp
        let engineTypeRaw = engine.engineType.rawValue
        let targetModelId = resolved.targetModelId
        let matchedAlias = resolved.matchedAlias
        let usedFallback = resolved.usedFallback
        let resourceMonitor = self.resourceMonitor
        let toolCallAuditRepository = self.toolCallAuditRepository
        let trafficInspectorStore = self.trafficInspectorStore
        let isPrivacyModeEnabled = self.isPrivacyModeEnabled
        let parser = prepared.makeStreamParser()

        try await lifecycleManager.beginInference()
        context.traceCollector?.markDeferredToStream()

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "text/event-stream"
        headers[HTTPField.Name.cacheControl] = "no-cache"
        headers[HTTPField.Name.connection] = "keep-alive"

        let body = ResponseBody(contentLength: nil) { writer in
            var firstTokenTime: Date?
            var ttftMs: Double = 0.0
            var completionTokensCount = 0
            var actualPromptTokens: Int?
            var actualCompletionTokens: Int?
            var actualPromptEvalTps: Double?
            var actualGenerationTps: Double?
            var actualCachedPromptTokens: Int = 0
            var actualPeakMemoryBytes: Int64 = 0
            var nextBlockIndex = 0
            var activeTextBlockIndex: Int?
            var activeThinkingBlockIndex: Int?
            var emittedAnyBlock = false
            var emittedToolUse = false

            func closeActiveThinkingBlockIfNeeded() async throws {
                if let idx = activeThinkingBlockIndex {
                    let blockStop = AnthropicEventContentBlockStop(index: idx)
                    let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_stop", value: blockStop)
                    try await writer.write(buf)
                    activeThinkingBlockIndex = nil
                }
            }

            func closeActiveTextBlockIfNeeded() async throws {
                if let idx = activeTextBlockIndex {
                    let blockStop = AnthropicEventContentBlockStop(index: idx)
                    let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_stop", value: blockStop)
                    try await writer.write(buf)
                    activeTextBlockIndex = nil
                }
            }

            func processEvents(_ events: [ToolStreamEvent]) async throws {
                for event in events {
                    switch event {
                    case .reasoning(let thinkingChunk):
                        try await closeActiveTextBlockIfNeeded()
                        if activeThinkingBlockIndex == nil {
                            let idx = nextBlockIndex
                            nextBlockIndex += 1
                            activeThinkingBlockIndex = idx
                            emittedAnyBlock = true
                            let blockStart = AnthropicEventContentBlockStart(
                                index: idx,
                                contentBlock: AnthropicResponseContentBlock(thinking: "")
                            )
                            let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_start", value: blockStart)
                            try await writer.write(buf)
                        }
                        if let idx = activeThinkingBlockIndex {
                            let deltaEvent = AnthropicEventContentBlockDelta(
                                index: idx,
                                delta: AnthropicTextDelta(thinking: thinkingChunk)
                            )
                            let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_delta", value: deltaEvent)
                            try await writer.write(buf)
                        }

                    case .text(let textChunk):
                        try await closeActiveThinkingBlockIfNeeded()
                        if activeTextBlockIndex == nil {
                            let idx = nextBlockIndex
                            nextBlockIndex += 1
                            activeTextBlockIndex = idx
                            emittedAnyBlock = true
                            let blockStart = AnthropicEventContentBlockStart(
                                index: idx,
                                contentBlock: AnthropicResponseContentBlock(text: "")
                            )
                            let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_start", value: blockStart)
                            try await writer.write(buf)
                        }
                        if let idx = activeTextBlockIndex {
                            let deltaEvent = AnthropicEventContentBlockDelta(
                                index: idx,
                                delta: AnthropicTextDelta(text: textChunk)
                            )
                            let buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_delta", value: deltaEvent)
                            try await writer.write(buf)
                        }

                    case .toolCall(let call, let wasRepaired):
                        try await closeActiveThinkingBlockIfNeeded()
                        try await closeActiveTextBlockIfNeeded()
                        let idx = nextBlockIndex
                        nextBlockIndex += 1
                        emittedAnyBlock = true
                        emittedToolUse = true
                        if !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                            try? await auditRepo.record(
                                clientApp: clientApp,
                                modelId: targetModelId,
                                protocolType: "anthropic",
                                toolName: call.name,
                                arguments: call.argumentsJSON,
                                wasRepaired: wasRepaired,
                                durationMs: Date().timeIntervalSince(startTime) * 1000.0
                            )
                        }

                        let toolBlockStart = AnthropicEventContentBlockStart(
                            index: idx,
                            contentBlock: AnthropicResponseContentBlock(
                                id: normalizeAnthropicToolUseId(call.id),
                                name: call.name,
                                input: .object([:])
                            )
                        )
                        var buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_start", value: toolBlockStart)
                        try await writer.write(buf)

                        let jsonDelta = AnthropicEventContentBlockDelta(
                            index: idx,
                            delta: AnthropicTextDelta(partialJson: call.argumentsJSON)
                        )
                        buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_delta", value: jsonDelta)
                        try await writer.write(buf)

                        let blockStop = AnthropicEventContentBlockStop(index: idx)
                        buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_stop", value: blockStop)
                        try await writer.write(buf)
                    }
                }
            }

            do {
                let initialMessage = AnthropicMessageResponse(
                    id: messageId,
                    type: "message",
                    role: "assistant",
                    model: targetModelId,
                    content: [],
                    stopReason: nil,
                    stopSequence: nil,
                    usage: AnthropicUsage(inputTokens: promptTokensCount, outputTokens: 0)
                )
                let startEvent = AnthropicEventMessageStart(message: initialMessage)
                var buf = try SSEStreamWriter.formatEventBuffer(event: "message_start", value: startEvent)
                try await writer.write(buf)

                let tokenStream = engine.generate(
                    prompt: prepared.fallbackPrompt,
                    messages: prepared.ipcMessages,
                    tools: prepared.nativeTools,
                    parameters: parameters
                )
                for try await token in tokenStream {
                    if Task.isCancelled {
                        throw CancellationError()
                    }

                    if firstTokenTime == nil {
                        let now = Date()
                        firstTokenTime = now
                        ttftMs = token.ttftMs ?? (now.timeIntervalSince(startTime) * 1000.0)
                    }
                    if !token.text.isEmpty || !token.isFinished {
                        completionTokensCount += 1
                    }
                    if let pt = token.promptTokens, pt > 0 { actualPromptTokens = pt }
                    if let ct = token.completionTokens, ct > 0 { actualCompletionTokens = ct }
                    if let ptps = token.promptEvalTps, ptps > 0 { actualPromptEvalTps = ptps }
                    if let gtps = token.generationTps, gtps > 0 { actualGenerationTps = gtps }
                    if let cached = token.cachedPromptTokens, cached > 0 { actualCachedPromptTokens = cached }
                    if let mem = token.peakMemoryBytes, mem > actualPeakMemoryBytes { actualPeakMemoryBytes = mem }

                    let events = parser.processChunk(token.text)
                    try await processEvents(events)
                }

                try await processEvents(parser.finish())
                try await closeActiveThinkingBlockIfNeeded()
                try await closeActiveTextBlockIfNeeded()

                if !emittedAnyBlock {
                    let blockStart = AnthropicEventContentBlockStart(
                        index: 0,
                        contentBlock: AnthropicResponseContentBlock(text: "")
                    )
                    buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_start", value: blockStart)
                    try await writer.write(buf)

                    let blockStop = AnthropicEventContentBlockStop(index: 0)
                    buf = try SSEStreamWriter.formatEventBuffer(event: "content_block_stop", value: blockStop)
                    try await writer.write(buf)
                }

                let messageDelta = AnthropicEventMessageDelta(
                    delta: AnthropicMessageDeltaBody(
                        stopReason: emittedToolUse ? "tool_use" : "end_turn",
                        stopSequence: nil
                    ),
                    usage: AnthropicOutputUsage(outputTokens: completionTokensCount)
                )
                buf = try SSEStreamWriter.formatEventBuffer(event: "message_delta", value: messageDelta)
                try await writer.write(buf)

                let messageStop = AnthropicEventMessageStop()
                buf = try SSEStreamWriter.formatEventBuffer(event: "message_stop", value: messageStop)
                try await writer.write(buf)

                let endTime = Date()
                let totalDurationMs = endTime.timeIntervalSince(startTime) * 1000.0
                let effectivePromptTokens = actualPromptTokens ?? promptTokensCount
                let effectiveCompletionTokens = actualCompletionTokens ?? completionTokensCount
                let genDurationSec = max(0.001, endTime.timeIntervalSince(firstTokenTime ?? endTime))
                let tps = actualGenerationTps ?? (effectiveCompletionTokens > 0 ? Double(effectiveCompletionTokens) / genDurationSec : 0.0)
                let prefillMs: Double = {
                    if let ptps = actualPromptEvalTps, ptps > 0, effectivePromptTokens > 0 {
                        return (Double(effectivePromptTokens) / ptps) * 1000.0
                    }
                    return max(0.0, ttftMs - queueMs)
                }()
                let decodeMs = firstTokenTime.map { max(0.0, endTime.timeIntervalSince($0) * 1000.0) } ?? 0.0
                let cacheHitRatio = effectivePromptTokens > 0
                    ? min(1.0, Double(actualCachedPromptTokens) / Double(effectivePromptTokens))
                    : 0.0
                let effectivePeakMemory = actualPeakMemoryBytes > 0
                    ? actualPeakMemoryBytes
                    : Int64(resourceMonitor?.currentMetrics().appAllocatedMemoryBytes ?? 0)

                await lifecycleManager.finishInference()
                await lifecycleManager.touchActive()
                await requestQueue.release(ticket)

                try? await requestLogRepository.logRequest(
                    modelId: targetModelId,
                    clientApp: clientApp,
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    ttftMs: ttftMs,
                    generationTps: tps,
                    totalDurationMs: totalDurationMs,
                    peakMemoryBytes: effectivePeakMemory,
                    engineType: engineTypeRaw
                )

                if let trafficInspectorStore {
                    let trace = TrafficTraceRecord(
                        timestamp: startTime,
                        method: "POST",
                        endpoint: "/v1/messages",
                        model: requestedModel,
                        resolvedModel: targetModelId,
                        routingAlias: matchedAlias,
                        usedFallbackModel: usedFallback,
                        statusCode: 200,
                        clientApp: clientApp,
                        isStreaming: true,
                        privacyRedacted: isPrivacyModeEnabled(),
                        timings: TrafficTimings(
                            queueMs: queueMs,
                            prefillMs: prefillMs,
                            decodeMs: decodeMs,
                            ttftMs: ttftMs,
                            totalMs: totalDurationMs,
                            cacheHitRatio: cacheHitRatio,
                            promptTokens: effectivePromptTokens,
                            completionTokens: effectiveCompletionTokens,
                            cachedPromptTokens: actualCachedPromptTokens
                        ),
                        toolBridge: prepared.buildToolBridgeTrace(parser: parser)
                    )
                    await trafficInspectorStore.record(trace, privacyMode: isPrivacyModeEnabled())
                }
            } catch {
                await engine.abortGeneration()
                await lifecycleManager.finishInference()
                await requestQueue.release(ticket)

                let endTime = Date()
                let totalDurationMs = endTime.timeIntervalSince(startTime) * 1000.0
                let effectivePromptTokens = actualPromptTokens ?? promptTokensCount
                let effectiveCompletionTokens = actualCompletionTokens ?? completionTokensCount
                let genDurationSec = max(0.001, endTime.timeIntervalSince(firstTokenTime ?? endTime))
                let tps = actualGenerationTps ?? (effectiveCompletionTokens > 0 ? Double(effectiveCompletionTokens) / genDurationSec : 0.0)
                let prefillMs = max(0.0, ttftMs - queueMs)
                let decodeMs = firstTokenTime.map { max(0.0, endTime.timeIntervalSince($0) * 1000.0) } ?? 0.0
                let effectivePeakMemory = actualPeakMemoryBytes > 0
                    ? actualPeakMemoryBytes
                    : Int64(resourceMonitor?.currentMetrics().appAllocatedMemoryBytes ?? 0)

                try? await requestLogRepository.logRequest(
                    modelId: targetModelId,
                    clientApp: clientApp,
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    ttftMs: ttftMs,
                    generationTps: tps,
                    totalDurationMs: totalDurationMs,
                    peakMemoryBytes: effectivePeakMemory,
                    engineType: engineTypeRaw
                )

                if let trafficInspectorStore {
                    let trace = TrafficTraceRecord(
                        timestamp: startTime,
                        method: "POST",
                        endpoint: "/v1/messages",
                        model: requestedModel,
                        resolvedModel: targetModelId,
                        routingAlias: matchedAlias,
                        usedFallbackModel: usedFallback,
                        statusCode: 500,
                        clientApp: clientApp,
                        isStreaming: true,
                        privacyRedacted: isPrivacyModeEnabled(),
                        timings: TrafficTimings(
                            queueMs: queueMs,
                            prefillMs: prefillMs,
                            decodeMs: decodeMs,
                            ttftMs: ttftMs,
                            totalMs: totalDurationMs,
                            cacheHitRatio: 0.0,
                            promptTokens: effectivePromptTokens,
                            completionTokens: effectiveCompletionTokens,
                            cachedPromptTokens: actualCachedPromptTokens
                        ),
                        toolBridge: prepared.buildToolBridgeTrace(parser: parser),
                        errorMessage: error.localizedDescription
                    )
                    await trafficInspectorStore.record(trace, privacyMode: isPrivacyModeEnabled())
                }

                throw error
            }
        }

        return Response(status: .ok, headers: headers, body: body)
    }

    private func normalizeAnthropicToolUseId(_ rawId: String) -> String {
        if rawId.hasPrefix("toolu_") {
            return rawId
        }
        let suffix = rawId.replacingOccurrences(of: "call_", with: "")
        return "toolu_\(suffix)"
    }

    private func ensureModelLoaded(resolved: ResolvedModel) async throws {
        let currentLoaded = await lifecycleManager.currentModelId
        if currentLoaded == resolved.targetModelId {
            return
        }

        await lifecycleManager.beginLoading(modelId: resolved.targetModelId)
        do {
            let modelURL = (try? await storagePoolManager.resolveModelPath(modelId: resolved.targetModelId))
                ?? FileManager.default.temporaryDirectory.appendingPathComponent(resolved.targetModelId)
            let config = await ModelProfileResolver.loadModelConfiguration(
                targetModelId: resolved.targetModelId,
                routeContextLength: resolved.contextLength,
                profileRepository: modelProfileRepository,
                storagePoolManager: storagePoolManager
            )
            try await engine.loadModel(from: modelURL, configuration: config)
            await lifecycleManager.finishLoading(modelId: resolved.targetModelId)
        } catch {
            try? await lifecycleManager.evictCurrentModel()
            throw error
        }
    }
}
