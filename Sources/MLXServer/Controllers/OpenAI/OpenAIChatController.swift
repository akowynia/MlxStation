import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct OpenAIChatController: Sendable {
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
        requestQueue: InferenceRequestQueue? = nil,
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
        self.requestQueue = requestQueue ?? InferenceRequestQueue()
        self.toolBridge = toolBridge
        self.modelProfileRepository = modelProfileRepository
        self.resourceMonitor = resourceMonitor
        self.toolCallAuditRepository = toolCallAuditRepository
        self.trafficInspectorStore = trafficInspectorStore
        self.diskKVCacheManager = diskKVCacheManager
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func handleChat(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let chatRequest = try JSONDecoder().decode(ChatCompletionRequest.self, from: buffer)
        let isStreaming = chatRequest.stream ?? false

        context.traceCollector?.updateMetadata(
            model: chatRequest.model,
            isStreaming: isStreaming
        )

        let totalImages = chatRequest.messages.reduce(0) { $0 + ($1.images?.count ?? 0) }
        guard totalImages <= ImageAttachment.maxImageCount else {
            throw HTTPError(.badRequest, message: "Maximum \(ImageAttachment.maxImageCount) images allowed per request.")
        }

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

            var resolvedSettings = await ModelProfileResolver.resolveParameters(
                targetModelId: resolved.targetModelId,
                profileRepository: modelProfileRepository,
                routeContextLength: resolved.contextLength,
                temperature: chatRequest.temperature ?? resolved.profileOverride?.temperature,
                topP: chatRequest.topP ?? resolved.profileOverride?.topP,
                maxTokens: chatRequest.maxTokens ?? resolved.profileOverride?.maxTokens,
                stopSequences: chatRequest.stop,
                seed: chatRequest.seed
            )

            var canonicalMessages = ModelProfileResolver.injectSystemPromptIfNeeded(
                messages: chatRequest.messages.map { $0.toCanonical() },
                defaultSystemPrompt: resolved.profileOverride?.systemPrompt ?? resolvedSettings.systemPrompt
            )

            if let responseFormat = chatRequest.responseFormat {
                let fmtType = responseFormat.type.lowercased()
                if fmtType == "json_object" || fmtType == "json_schema" {
                    resolvedSettings.parameters.responseFormatType = fmtType
                    let schemaJSON = responseFormat.jsonSchema?.schema?.jsonString(prettyPrinted: false)
                    resolvedSettings.parameters.responseJsonSchema = schemaJSON
                    resolvedSettings.parameters = resolvedSettings.parameters.sanitized()

                    let instruction: String
                    if let schemaJSON {
                        instruction = "CRITICAL: Respond ONLY with valid JSON conforming to this JSON Schema: \(schemaJSON). Do not include markdown fences or explanatory prose."
                    } else {
                        instruction = "CRITICAL: Respond ONLY with a valid JSON object. Do not include markdown fences or explanatory prose."
                    }
                    canonicalMessages = Self.appendSystemInstruction(instruction, to: canonicalMessages)
                }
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

            let prompt = prepared.fallbackPrompt
            let promptTokensCount = max(1, prompt.utf8.count / 4)
            var parameters = resolvedSettings.parameters
            if parameters.promptCachingEnabled, let diskManager = diskKVCacheManager {
                parameters.diskCacheDir = try? await diskManager.resolveCacheDirectoryURL().path
                parameters = parameters.sanitized()
            }

            if isStreaming {
                return try await handleStreamingChat(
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
                return try await handleNonStreamingChat(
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

    /// Handles `POST /v1/completions` (OpenAI legacy text & Fill-In-the-Middle completions).
    public func handleLegacyCompletion(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let completionRequest = try JSONDecoder().decode(LegacyCompletionRequest.self, from: buffer)

        let resolved = try await modelResolver.resolve(modelName: completionRequest.model)
        context.traceCollector?.updateMetadata(
            model: completionRequest.model,
            resolvedModel: resolved.targetModelId,
            routingAlias: resolved.matchedAlias,
            usedFallbackModel: resolved.usedFallback,
            isStreaming: completionRequest.stream ?? false
        )

        let ticket = try await requestQueue.acquire()
        let queueMs = max(0.0, Date().timeIntervalSince(context.requestStartTime) * 1000.0)

        do {
            try await ensureModelLoaded(resolved: resolved)

            let resolvedSettings = await ModelProfileResolver.resolveParameters(
                targetModelId: resolved.targetModelId,
                profileRepository: modelProfileRepository,
                routeContextLength: resolved.contextLength,
                temperature: completionRequest.temperature ?? resolved.profileOverride?.temperature,
                topP: completionRequest.topP ?? resolved.profileOverride?.topP,
                maxTokens: completionRequest.maxTokens ?? resolved.profileOverride?.maxTokens,
                stopSequences: completionRequest.stop,
                seed: completionRequest.seed
            )

            let effectivePrompt = Self.buildFIMPrompt(
                prefix: completionRequest.prompt,
                suffix: completionRequest.suffix,
                modelId: resolved.targetModelId
            )
            let promptTokensCount = max(1, effectivePrompt.utf8.count / 4)

            if completionRequest.stream ?? false {
                return try await handleStreamingLegacyCompletion(
                    ticket: ticket,
                    requestedModel: completionRequest.model,
                    resolved: resolved,
                    prompt: effectivePrompt,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: resolvedSettings.parameters,
                    context: context
                )
            } else {
                return try await handleNonStreamingLegacyCompletion(
                    ticket: ticket,
                    resolved: resolved,
                    prompt: effectivePrompt,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: resolvedSettings.parameters,
                    context: context
                )
            }
        } catch {
            await requestQueue.release(ticket)
            throw error
        }
    }

    private func handleNonStreamingChat(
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
        var actualPeakMemoryBytes: Int64 = 0
        var accumulatedText = ""
        var accumulatedReasoning = ""
        var collectedToolCalls: [(call: CanonicalToolCall, wasRepaired: Bool)] = []
        let parser = prepared.makeStreamParser()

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
                if let read = token.cacheReadInputTokens, read > actualCachedPromptTokens { actualCachedPromptTokens = read }
                if let mem = token.peakMemoryBytes, mem > actualPeakMemoryBytes { actualPeakMemoryBytes = mem }
                let events = parser.processChunk(token.text)
                for event in events {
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

            let openAIToolCalls: [OpenAIToolCall]? = collectedToolCalls.isEmpty
                ? nil
                : collectedToolCalls.map { item in
                    OpenAIToolCall(
                        id: item.call.id,
                        type: "function",
                        function: OpenAIToolCallFunction(name: item.call.name, arguments: item.call.argumentsJSON)
                    )
                }

            if !collectedToolCalls.isEmpty && !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                for item in collectedToolCalls {
                    try? await auditRepo.record(
                        clientApp: context.clientApp,
                        modelId: resolved.targetModelId,
                        protocolType: "openai",
                        toolName: item.call.name,
                        arguments: item.call.argumentsJSON,
                        wasRepaired: item.wasRepaired,
                        durationMs: totalDurationMs
                    )
                }
            }

            let finishReason = collectedToolCalls.isEmpty ? "stop" : "tool_calls"
            var finalText = accumulatedText
            var extraRepairs: [ToolBridgeRepairTrace] = []
            if parameters.responseFormatType == "json_object" || parameters.responseFormatType == "json_schema" {
                if let repaired = JSONRepairEngine().repairAndParseObject(from: finalText) {
                    extraRepairs.append(
                        ToolBridgeRepairTrace(
                            toolName: "response_format",
                            rawPayload: accumulatedText,
                            repairedJSON: repaired.jsonString,
                            wasRepaired: repaired.wasRepaired,
                            appliedRules: repaired.appliedRules
                        )
                    )
                    finalText = repaired.jsonString
                }
            }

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
            context.traceCollector?.setToolBridge(
                prepared.buildToolBridgeTrace(parser: parser, extraRepairs: extraRepairs)
            )

            let messageContent: String? = (collectedToolCalls.isEmpty || !finalText.isEmpty)
                ? finalText
                : nil
            let reasoningText: String? = accumulatedReasoning.isEmpty ? nil : accumulatedReasoning

            let responseDTO = ChatCompletionResponse(
                model: resolved.targetModelId,
                choices: [
                    ChatCompletionResponse.Choice(
                        index: 0,
                        message: ChatMessage(
                            role: "assistant",
                            content: messageContent,
                            toolCalls: openAIToolCalls,
                            reasoningContent: reasoningText
                        ),
                        finishReason: finishReason
                    )
                ],
                usage: ChatCompletionResponse.Usage(
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    totalTokens: effectivePromptTokens + effectiveCompletionTokens,
                    promptTokensDetails: actualCachedPromptTokens > 0
                        ? ChatCompletionResponse.PromptTokensDetails(cachedTokens: actualCachedPromptTokens)
                        : nil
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
            let prefillMs = max(0.0, ttftMs - queueMs)
            let decodeMs = firstTokenTime.map { max(0.0, endTime.timeIntervalSince($0) * 1000.0) } ?? 0.0
            let effectivePeakMemory = actualPeakMemoryBytes > 0
                ? actualPeakMemoryBytes
                : Int64(resourceMonitor?.currentMetrics().appAllocatedMemoryBytes ?? 0)

            context.traceCollector?.setTimings(
                TrafficTimings(
                    queueMs: queueMs,
                    prefillMs: prefillMs,
                    decodeMs: decodeMs,
                    ttftMs: ttftMs,
                    totalMs: totalDurationMs,
                    cacheHitRatio: 0.0,
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    cachedPromptTokens: actualCachedPromptTokens
                )
            )
            context.traceCollector?.setToolBridge(prepared.buildToolBridgeTrace(parser: parser))
            context.traceCollector?.setErrorMessage(error.localizedDescription)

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

    private func handleStreamingChat(
        ticket: InferenceRequestQueue.Ticket,
        requestedModel: String,
        resolved: ResolvedModel,
        prepared: PreparedToolBridge,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        context: MLXRequestContext
    ) async throws -> Response {
        let streamId = "chatcmpl-\(UUID().uuidString.prefix(12))"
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
            var hasSentRole = false
            var hasSentFinish = false
            var nextToolIndex = 0
            var hasToolCalls = false

            func writeChunk(
                content: String? = nil,
                reasoningContent: String? = nil,
                toolCalls: [OpenAIStreamToolCallDelta]? = nil,
                finishReason: String? = nil
            ) async throws {
                let role: String? = hasSentRole ? nil : "assistant"
                hasSentRole = true
                if finishReason != nil {
                    hasSentFinish = true
                }
                let chunk = ChatCompletionChunk(
                    id: streamId,
                    model: targetModelId,
                    choices: [
                        ChatCompletionChunk.Choice(
                            index: 0,
                            delta: ChatCompletionChunk.Delta(
                                role: role,
                                content: content,
                                reasoningContent: reasoningContent,
                                toolCalls: toolCalls
                            ),
                            finishReason: finishReason
                        )
                    ]
                )
                let chunkBuffer = try SSEStreamWriter.formatBuffer(chunk)
                try await writer.write(chunkBuffer)
            }

            func emitEvents(_ events: [ToolStreamEvent], isStreamEnding: Bool) async throws {
                for (idx, event) in events.enumerated() {
                    let isLastEvent = isStreamEnding && (idx == events.count - 1)
                    switch event {
                    case .text(let t):
                        let reason: String? = isLastEvent ? (hasToolCalls ? "tool_calls" : "stop") : nil
                        try await writeChunk(content: t, finishReason: reason)
                    case .toolCall(let call, let wasRepaired):
                        hasToolCalls = true
                        if !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                            try? await auditRepo.record(
                                clientApp: clientApp,
                                modelId: targetModelId,
                                protocolType: "openai",
                                toolName: call.name,
                                arguments: call.argumentsJSON,
                                wasRepaired: wasRepaired,
                                durationMs: Date().timeIntervalSince(startTime) * 1000.0
                            )
                        }
                        let toolDelta = OpenAIStreamToolCallDelta(
                            index: nextToolIndex,
                            id: call.id,
                            type: "function",
                            function: OpenAIStreamToolCallFunctionDelta(
                                name: call.name,
                                arguments: call.argumentsJSON
                            )
                        )
                        nextToolIndex += 1
                        let reason: String? = isLastEvent ? "tool_calls" : nil
                        try await writeChunk(toolCalls: [toolDelta], finishReason: reason)
                    case .reasoning(let r):
                        let reason: String? = isLastEvent ? (hasToolCalls ? "tool_calls" : "stop") : nil
                        try await writeChunk(reasoningContent: r, finishReason: reason)
                    }
                }
            }

            do {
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

                    var events = parser.processChunk(token.text)
                    if token.isFinished {
                        events.append(contentsOf: parser.finish())
                    }

                    try await emitEvents(events, isStreamEnding: token.isFinished)
                }

                let remaining = parser.finish()
                if !remaining.isEmpty {
                    try await emitEvents(remaining, isStreamEnding: true)
                }

                if !hasSentFinish {
                    try await writeChunk(finishReason: hasToolCalls ? "tool_calls" : "stop")
                }

                let doneBuffer = SSEStreamWriter.doneBuffer()
                try await writer.write(doneBuffer)
                try await writer.finish(nil)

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
                        endpoint: "/v1/chat/completions",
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
                await lifecycleManager.touchActive()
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
                        endpoint: "/v1/chat/completions",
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

    private func handleNonStreamingLegacyCompletion(
        ticket: InferenceRequestQueue.Ticket,
        resolved: ResolvedModel,
        prompt: String,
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
        var actualPeakMemoryBytes: Int64 = 0
        var accumulatedText = ""

        try await lifecycleManager.beginInference()

        do {
            let stream = engine.generate(prompt: prompt, messages: nil, tools: nil, parameters: parameters)
            for try await token in stream {
                if firstTokenTime == nil {
                    let now = Date()
                    firstTokenTime = now
                    ttftMs = token.ttftMs ?? (now.timeIntervalSince(startTime) * 1000.0)
                }
                if !token.text.isEmpty {
                    completionTokensCount += 1
                    accumulatedText += token.text
                }
                if let pt = token.promptTokens, pt > 0 { actualPromptTokens = pt }
                if let ct = token.completionTokens, ct > 0 { actualCompletionTokens = ct }
                if let ptps = token.promptEvalTps, ptps > 0 { actualPromptEvalTps = ptps }
                if let gtps = token.generationTps, gtps > 0 { actualGenerationTps = gtps }
                if let cached = token.cachedPromptTokens, cached > 0 { actualCachedPromptTokens = cached }
                if let read = token.cacheReadInputTokens, read > actualCachedPromptTokens { actualCachedPromptTokens = read }
                if let mem = token.peakMemoryBytes, mem > actualPeakMemoryBytes { actualPeakMemoryBytes = mem }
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

            let responseDTO = LegacyCompletionResponse(
                model: resolved.targetModelId,
                choices: [
                    LegacyCompletionResponse.Choice(text: accumulatedText, index: 0, finishReason: "stop")
                ],
                usage: ChatCompletionResponse.Usage(
                    promptTokens: effectivePromptTokens,
                    completionTokens: effectiveCompletionTokens,
                    totalTokens: effectivePromptTokens + effectiveCompletionTokens,
                    promptTokensDetails: actualCachedPromptTokens > 0
                        ? ChatCompletionResponse.PromptTokensDetails(cachedTokens: actualCachedPromptTokens)
                        : nil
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
            throw error
        }
    }

    private func handleStreamingLegacyCompletion(
        ticket: InferenceRequestQueue.Ticket,
        requestedModel: String,
        resolved: ResolvedModel,
        prompt: String,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        context: MLXRequestContext
    ) async throws -> Response {
        let streamId = "cmpl-\(UUID().uuidString.prefix(12))"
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
        let trafficInspectorStore = self.trafficInspectorStore
        let isPrivacyModeEnabled = self.isPrivacyModeEnabled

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

            do {
                let stream = engine.generate(prompt: prompt, messages: nil, tools: nil, parameters: parameters)
                for try await token in stream {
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

                    if !token.text.isEmpty || token.isFinished {
                        let chunk = LegacyCompletionChunk(
                            id: streamId,
                            model: targetModelId,
                            choices: [
                                LegacyCompletionChunk.Choice(
                                    text: token.text,
                                    index: 0,
                                    finishReason: token.isFinished ? "stop" : nil
                                )
                            ]
                        )
                        let buf = try SSEStreamWriter.formatBuffer(chunk)
                        try await writer.write(buf)
                    }
                }

                try await writer.write(SSEStreamWriter.doneBuffer())
                try await writer.finish(nil)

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
                        endpoint: "/v1/completions",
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
                        )
                    )
                    await trafficInspectorStore.record(trace, privacyMode: isPrivacyModeEnabled())
                }
            } catch {
                await engine.abortGeneration()
                await lifecycleManager.finishInference()
                await lifecycleManager.touchActive()
                await requestQueue.release(ticket)

                if let trafficInspectorStore {
                    let elapsedMs = max(0.0, Date().timeIntervalSince(startTime) * 1000.0)
                    let trace = TrafficTraceRecord(
                        timestamp: startTime,
                        method: "POST",
                        endpoint: "/v1/completions",
                        model: requestedModel,
                        resolvedModel: targetModelId,
                        routingAlias: matchedAlias,
                        usedFallbackModel: usedFallback,
                        statusCode: 500,
                        clientApp: clientApp,
                        isStreaming: true,
                        privacyRedacted: isPrivacyModeEnabled(),
                        timings: TrafficTimings(queueMs: queueMs, totalMs: elapsedMs),
                        errorMessage: error.localizedDescription
                    )
                    await trafficInspectorStore.record(trace, privacyMode: isPrivacyModeEnabled())
                }
                throw error
            }
        }

        return Response(status: .ok, headers: headers, body: body)
    }

    public static func buildFIMPrompt(prefix: String, suffix: String?, modelId: String) -> String {
        guard let suffix, !suffix.isEmpty else {
            return prefix
        }
        let lower = modelId.lowercased()
        if lower.contains("deepseek") {
            return "<｜fim▁begin｜>\(prefix)<｜fim▁hole｜>\(suffix)<｜fim▁end｜>"
        } else if lower.contains("starcoder") || lower.contains("santacoder") {
            return "<fim_prefix>\(prefix)<fim_suffix>\(suffix)<fim_middle>"
        } else if lower.contains("codellama") {
            return "<PRE> \(prefix) <SUF>\(suffix) <MID>"
        } else {
            return "<|fim_prefix|>\(prefix)<|fim_suffix|>\(suffix)<|fim_middle|>"
        }
    }

    private static func appendSystemInstruction(
        _ instruction: String,
        to messages: [CanonicalChatMessage]
    ) -> [CanonicalChatMessage] {
        var updated = messages
        if let firstIdx = updated.firstIndex(where: { $0.role == "system" }) {
            let existing = updated[firstIdx].content ?? ""
            let merged = existing.isEmpty ? instruction : "\(existing)\n\n\(instruction)"
            updated[firstIdx] = CanonicalChatMessage(
                role: "system",
                content: merged,
                name: updated[firstIdx].name,
                images: updated[firstIdx].images
            )
        } else {
            updated.insert(CanonicalChatMessage(role: "system", content: instruction), at: 0)
        }
        return updated
    }
}
