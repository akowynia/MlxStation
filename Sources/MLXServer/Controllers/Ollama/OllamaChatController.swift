import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct OllamaChatController: Sendable {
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
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func handleChat(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let chatRequest = try JSONDecoder().decode(OllamaChatRequest.self, from: buffer)

        let canonicalMessages: [CanonicalChatMessage]
        do {
            canonicalMessages = try (chatRequest.messages ?? []).map { try $0.toCanonicalValidated() }
        } catch {
            throw HTTPError(.badRequest, message: "Invalid image attachment: \(error.localizedDescription)")
        }
        let totalImages = canonicalMessages.reduce(0) { $0 + ($1.images?.count ?? 0) }
        guard totalImages <= ImageAttachment.maxImageCount else {
            throw HTTPError(.badRequest, message: "Maximum \(ImageAttachment.maxImageCount) images allowed per request.")
        }
        let canonicalTools = (chatRequest.tools ?? []).map { $0.toCanonical() }

        return try await executeGeneration(
            rawModelName: chatRequest.model,
            rawPrompt: nil,
            canonicalMessages: canonicalMessages,
            canonicalTools: canonicalTools,
            stream: chatRequest.stream ?? true,
            isChat: true,
            options: chatRequest.options,
            context: context
        )
    }

    public func handleGenerate(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let generateRequest = try JSONDecoder().decode(OllamaChatRequest.self, from: buffer)

        return try await executeGeneration(
            rawModelName: generateRequest.model,
            rawPrompt: generateRequest.prompt ?? "",
            canonicalMessages: nil,
            canonicalTools: [],
            stream: generateRequest.stream ?? true,
            isChat: false,
            options: generateRequest.options,
            context: context
        )
    }

    private func executeGeneration(
        rawModelName: String,
        rawPrompt: String?,
        canonicalMessages: [CanonicalChatMessage]?,
        canonicalTools: [CanonicalToolDefinition],
        stream: Bool,
        isChat: Bool,
        options: OllamaOptions?,
        context: MLXRequestContext
    ) async throws -> Response {
        let resolved = try await modelResolver.resolve(
            modelName: rawModelName.replacingOccurrences(of: ":latest", with: "")
        )
        context.traceCollector?.updateMetadata(
            model: rawModelName,
            resolvedModel: resolved.targetModelId,
            routingAlias: resolved.matchedAlias,
            usedFallbackModel: resolved.usedFallback,
            isStreaming: stream
        )

        let ticket = try await requestQueue.acquire()
        let queueMs = max(0.0, Date().timeIntervalSince(context.requestStartTime) * 1000.0)

        do {
            try await ensureModelLoaded(resolved: resolved)

            let resolvedSettings = await ModelProfileResolver.resolveParameters(
                targetModelId: resolved.targetModelId,
                profileRepository: modelProfileRepository,
                routeContextLength: resolved.contextLength,
                temperature: options?.temperature ?? resolved.profileOverride?.temperature,
                topP: options?.topP ?? resolved.profileOverride?.topP,
                maxTokens: options?.numPredict ?? resolved.profileOverride?.maxTokens,
                stopSequences: options?.stop
            )

            let effectivePrompt: String
            let ipcMessages: [IPCMessage]?
            let nativeTools: [CanonicalToolDefinition]?
            let parser: ToolCallStreamParser
            let preparedBridge: PreparedToolBridge?

            if let canonicalMessages {
                let effectiveMessages = ModelProfileResolver.injectSystemPromptIfNeeded(
                    messages: canonicalMessages,
                    defaultSystemPrompt: resolved.profileOverride?.systemPrompt ?? resolvedSettings.systemPrompt
                )
                let prepared = await toolBridge.prepare(
                    messages: effectiveMessages,
                    tools: canonicalTools,
                    toolChoice: .auto,
                    targetModelId: resolved.targetModelId,
                    storagePoolManager: storagePoolManager
                )
                preparedBridge = prepared
                effectivePrompt = prepared.fallbackPrompt
                ipcMessages = prepared.ipcMessages
                nativeTools = prepared.nativeTools
                parser = prepared.makeStreamParser()
            } else {
                preparedBridge = nil
                effectivePrompt = rawPrompt ?? ""
                ipcMessages = nil
                nativeTools = nil
                parser = ToolCallStreamParser(allowedTools: [], toolChoice: .none)
            }

            let promptTokensCount = max(1, effectivePrompt.utf8.count / 4)
            let parameters = resolvedSettings.parameters

            if stream {
                return try await streamResponse(
                    ticket: ticket,
                    requestedModel: rawModelName,
                    resolved: resolved,
                    prompt: effectivePrompt,
                    messages: ipcMessages,
                    nativeTools: nativeTools,
                    preparedBridge: preparedBridge,
                    parser: parser,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: parameters,
                    isChat: isChat,
                    context: context
                )
            } else {
                return try await nonStreamResponse(
                    ticket: ticket,
                    resolved: resolved,
                    prompt: effectivePrompt,
                    messages: ipcMessages,
                    nativeTools: nativeTools,
                    preparedBridge: preparedBridge,
                    parser: parser,
                    promptTokensCount: promptTokensCount,
                    queueMs: queueMs,
                    parameters: parameters,
                    isChat: isChat,
                    context: context
                )
            }
        } catch {
            await requestQueue.release(ticket)
            throw error
        }
    }

    private func nonStreamResponse(
        ticket: InferenceRequestQueue.Ticket,
        resolved: ResolvedModel,
        prompt: String,
        messages: [IPCMessage]?,
        nativeTools: [CanonicalToolDefinition]?,
        preparedBridge: PreparedToolBridge?,
        parser: ToolCallStreamParser,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        isChat: Bool,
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
        var collectedToolCalls: [OllamaToolCall] = []
        var collectedRawCalls: [(call: CanonicalToolCall, wasRepaired: Bool)] = []

        try await lifecycleManager.beginInference()

        do {
            let tokenStream = engine.generate(
                prompt: prompt,
                messages: messages,
                tools: nativeTools,
                parameters: parameters
            )
            for try await token in tokenStream {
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
                if let mem = token.peakMemoryBytes, mem > actualPeakMemoryBytes { actualPeakMemoryBytes = mem }
                for event in parser.processChunk(token.text) {
                    switch event {
                    case .text(let t):
                        accumulatedText += t
                    case .toolCall(let call, let wasRepaired):
                        collectedRawCalls.append((call: call, wasRepaired: wasRepaired))
                        collectedToolCalls.append(
                            OllamaToolCall(
                                function: OllamaToolCallFunction(
                                    name: call.name,
                                    arguments: call.resolvedArgumentsObject()
                                )
                            )
                        )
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
                    collectedRawCalls.append((call: call, wasRepaired: wasRepaired))
                    collectedToolCalls.append(
                        OllamaToolCall(
                            function: OllamaToolCallFunction(
                                name: call.name,
                                arguments: call.resolvedArgumentsObject()
                            )
                        )
                    )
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
            if let preparedBridge {
                context.traceCollector?.setToolBridge(preparedBridge.buildToolBridgeTrace(parser: parser))
            }

            let totalDurationNanos = Int64(totalDurationMs * 1_000_000)
            let evalDurationNanos = Int64(genDurationSec * 1_000_000_000)

            if !collectedRawCalls.isEmpty && !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                for item in collectedRawCalls {
                    try? await auditRepo.record(
                        clientApp: context.clientApp,
                        modelId: resolved.targetModelId,
                        protocolType: "ollama",
                        toolName: item.call.name,
                        arguments: item.call.argumentsJSON,
                        wasRepaired: item.wasRepaired,
                        durationMs: totalDurationMs
                    )
                }
            }

            let thinkingPayload = accumulatedReasoning.isEmpty ? nil : accumulatedReasoning
            let responseObj = OllamaResponse(
                model: resolved.targetModelId,
                message: isChat
                    ? OllamaChatMessage(
                        role: "assistant",
                        content: accumulatedText,
                        thinking: thinkingPayload,
                        toolCalls: collectedToolCalls.isEmpty ? nil : collectedToolCalls
                    )
                    : nil,
                response: isChat ? nil : accumulatedText,
                thinking: isChat ? nil : thinkingPayload,
                done: true,
                totalDuration: totalDurationNanos,
                loadDuration: 0,
                promptEvalCount: effectivePromptTokens,
                evalCount: effectiveCompletionTokens,
                evalDuration: evalDurationNanos
            )

            let data = try JSONEncoder().encode(responseObj)
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)

            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
        } catch {
            await engine.abortGeneration()
            await lifecycleManager.finishInference()
            await requestQueue.release(ticket)
            throw error
        }
    }

    private func streamResponse(
        ticket: InferenceRequestQueue.Ticket,
        requestedModel: String,
        resolved: ResolvedModel,
        prompt: String,
        messages: [IPCMessage]?,
        nativeTools: [CanonicalToolDefinition]?,
        preparedBridge: PreparedToolBridge?,
        parser: ToolCallStreamParser,
        promptTokensCount: Int,
        queueMs: Double,
        parameters: GenerationParameters,
        isChat: Bool,
        context: MLXRequestContext
    ) async throws -> Response {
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

        try await lifecycleManager.beginInference()
        context.traceCollector?.markDeferredToStream()

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/x-ndjson"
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

            func writeEvents(_ events: [ToolStreamEvent]) async throws {
                for event in events {
                    switch event {
                    case .text(let t):
                        let packet = OllamaResponse(
                            model: targetModelId,
                            message: isChat ? OllamaChatMessage(role: "assistant", content: t) : nil,
                            response: isChat ? nil : t,
                            done: false
                        )
                        let chunkBuffer = try NDJSONStreamWriter.formatBuffer(packet)
                        try await writer.write(chunkBuffer)
                    case .toolCall(let call, let wasRepaired):
                        if isChat {
                            if !isPrivacyModeEnabled(), let auditRepo = toolCallAuditRepository {
                                try? await auditRepo.record(
                                    clientApp: clientApp,
                                    modelId: targetModelId,
                                    protocolType: "ollama",
                                    toolName: call.name,
                                    arguments: call.argumentsJSON,
                                    wasRepaired: wasRepaired,
                                    durationMs: Date().timeIntervalSince(startTime) * 1000.0
                                )
                            }
                            let ollamaCall = OllamaToolCall(
                                function: OllamaToolCallFunction(
                                    name: call.name,
                                    arguments: call.resolvedArgumentsObject()
                                )
                            )
                            let packet = OllamaResponse(
                                model: targetModelId,
                                message: OllamaChatMessage(
                                    role: "assistant",
                                    content: "",
                                    toolCalls: [ollamaCall]
                                ),
                                response: nil,
                                done: false
                            )
                            let chunkBuffer = try NDJSONStreamWriter.formatBuffer(packet)
                            try await writer.write(chunkBuffer)
                        }
                    case .reasoning(let r):
                        let packet = OllamaResponse(
                            model: targetModelId,
                            message: isChat ? OllamaChatMessage(role: "assistant", content: "", thinking: r) : nil,
                            response: isChat ? nil : "",
                            thinking: isChat ? nil : r,
                            done: false
                        )
                        let chunkBuffer = try NDJSONStreamWriter.formatBuffer(packet)
                        try await writer.write(chunkBuffer)
                    }
                }
            }

            do {
                let tokenStream = engine.generate(
                    prompt: prompt,
                    messages: messages,
                    tools: nativeTools,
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
                    try await writeEvents(events)
                }

                try await writeEvents(parser.finish())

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
                let totalDurationNanos = Int64(totalDurationMs * 1_000_000)
                let evalDurationNanos = Int64(genDurationSec * 1_000_000_000)

                let finalPacket = OllamaResponse(
                    model: targetModelId,
                    message: isChat ? OllamaChatMessage(role: "assistant", content: "") : nil,
                    response: isChat ? nil : "",
                    done: true,
                    totalDuration: totalDurationNanos,
                    loadDuration: 0,
                    promptEvalCount: effectivePromptTokens,
                    evalCount: effectiveCompletionTokens,
                    evalDuration: evalDurationNanos
                )

                let finalBuffer = try NDJSONStreamWriter.formatBuffer(finalPacket)
                try await writer.write(finalBuffer)
                try await writer.finish(nil)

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
                        endpoint: isChat ? "/api/chat" : "/api/generate",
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
                        toolBridge: preparedBridge?.buildToolBridgeTrace(parser: parser)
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
                        endpoint: isChat ? "/api/chat" : "/api/generate",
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
                        toolBridge: preparedBridge?.buildToolBridgeTrace(parser: parser),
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
}
