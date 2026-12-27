import Foundation
import os
import CoreImage
import MLX
import MLXRandom
import MLXLMCommon
import MLXVLM
import MLXCore

private final class AtomicAbortFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    func set(_ value: Bool) {
        lock.withLock { $0 = value }
    }

    func get() -> Bool {
        lock.withLock { $0 }
    }
}

public actor MLXSwiftEngine: InferenceEngine {
    public nonisolated let engineType: EngineType = .nativeSwift

    private var _status: EngineStatus = .idle
    private var loadedModelContainer: ModelContainer?
    private var currentConfiguration: ModelConfiguration?
    private var activeGenerationTask: Task<Void, Never>?
    private var diskKVCacheManager: DiskKVCacheManager?
    private let abortFlag = AtomicAbortFlag()

    public init(diskKVCacheManager: DiskKVCacheManager? = nil) {
        self.diskKVCacheManager = diskKVCacheManager
    }

    public func setDiskKVCacheManager(_ manager: DiskKVCacheManager?) {
        self.diskKVCacheManager = manager
    }

    public var status: EngineStatus {
        _status
    }

    private func setStatus(_ newStatus: EngineStatus) {
        _status = newStatus
    }

    public func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws {
        setStatus(.loading(progress: 0.1))

        do {
            let lmConfig = MLXLMCommon.ModelConfiguration(directory: localURL)
            let preprocURL = localURL.appendingPathComponent("preprocessor_config.json")
            let hasPreprocessorConfig = FileManager.default.fileExists(atPath: preprocURL.path)

            let container: ModelContainer
            if hasPreprocessorConfig {
                do {
                    container = try await MLXVLM.VLMModelFactory.shared.loadContainer(
                        configuration: lmConfig,
                        progressHandler: { [weak self] progress in
                            guard let self = self else { return }
                            Task {
                                await self.setStatus(.loading(progress: progress.fractionCompleted))
                            }
                        }
                    )
                } catch {
                    container = try await MLXLMCommon.loadModelContainer(
                        configuration: lmConfig,
                        progressHandler: { [weak self] progress in
                            guard let self = self else { return }
                            Task {
                                await self.setStatus(.loading(progress: progress.fractionCompleted))
                            }
                        }
                    )
                }
            } else {
                container = try await MLXLMCommon.loadModelContainer(
                    configuration: lmConfig,
                    progressHandler: { [weak self] progress in
                        guard let self = self else { return }
                        Task {
                            await self.setStatus(.loading(progress: progress.fractionCompleted))
                        }
                    }
                )
            }

            self.loadedModelContainer = container
            self.currentConfiguration = configuration

            if configuration.warmupOnLoad {
                try? await runWarmup(container: container)
            }

            self._status = .ready(modelId: configuration.modelId)
        } catch {
            setStatus(.error(message: error.localizedDescription))
            MLX.GPU.clearCache()
            throw error
        }
    }

    private func runWarmup(container: ModelContainer) async throws {
        try await container.perform { context in
            let warmupInput = try await context.processor.prepare(input: UserInput(prompt: "hi"))
            var params = MLXLMCommon.GenerateParameters()
            params.maxTokens = 1
            params.temperature = 0.0
            let cache = context.model.newCache(parameters: params)
            let iterator = try TokenIterator(
                input: warmupInput,
                model: context.model,
                cache: cache,
                parameters: params
            )
            for _ in iterator {
                break
            }
            Stream.gpu.synchronize()
        }
    }

    public nonisolated func generate(
        prompt: String,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: messages, tools: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.executeGeneration(
                    prompt: prompt,
                    messages: messages,
                    tools: tools,
                    parameters: parameters.sanitized(),
                    continuation: continuation
                )
            }

            Task {
                await self.setActiveTask(task)
            }

            continuation.onTermination = { [weak self] _ in
                task.cancel()
                guard let self = self else { return }
                Task {
                    await self.clearActiveTask(ifMatches: task)
                }
            }
        }
    }

    private func setActiveTask(_ task: Task<Void, Never>) {
        self.activeGenerationTask = task
    }

    private func clearActiveTask(ifMatches task: Task<Void, Never>) {
        if self.activeGenerationTask == task {
            self.activeGenerationTask = nil
        }
    }

    private func updateGeneratingTPS(_ tps: Double) {
        self._status = .generating(tokensPerSecond: tps)
    }

    private func executeGeneration(
        prompt: String,
        messages: [IPCMessage]? = nil,
        tools: [CanonicalToolDefinition]? = nil,
        parameters: GenerationParameters,
        continuation: AsyncThrowingStream<GenerationToken, Error>.Continuation
    ) async {
        guard let container = self.loadedModelContainer,
              let currentModelId = self.currentConfiguration?.modelId else {
            continuation.finish(throwing: MLXStationError.modelNotLoaded)
            return
        }

        self._status = .generating(tokensPerSecond: 0.0)
        self.abortFlag.set(false)

        let streamer = SwiftTokenStreamer()
        let abortFlagRef = self.abortFlag

        do {
            if let seed = parameters.seed {
                MLXRandom.seed(seed)
            }

            var genParams = MLXLMCommon.GenerateParameters()
            genParams.temperature = parameters.temperature
            genParams.topP = parameters.topP
            genParams.maxTokens = parameters.maxTokens
            genParams.maxKVSize = parameters.maxKVSize ?? currentConfiguration?.contextLength
            genParams.kvBits = parameters.kvBits
            genParams.kvGroupSize = parameters.kvGroupSize
            genParams.quantizedKVStart = parameters.quantizedKVStart
            genParams.prefillStepSize = parameters.prefillStepSize
            if abs(parameters.repetitionPenalty - 1.0) > 0.0001 {
                genParams.repetitionPenalty = parameters.repetitionPenalty
                genParams.repetitionContextSize = parameters.repetitionContextSize
            }
            let stopSequences = parameters.stopSequences
            let finalGenParams = genParams

            let metricsBox = SwiftMetricsBox()
            let diskCacheManagerRef = self.diskKVCacheManager
            let adapterPathRef = currentConfiguration?.adapterPath

            try await container.perform { [weak self] context in
                let rawMessages: [MLXLMCommon.Message]? = messages?.map { msg in
                    var dict: [String: Any] = [
                        "role": msg.role,
                        "content": msg.content
                    ]
                    if let name = msg.name, !name.isEmpty {
                        dict["name"] = name
                    }
                    if let toolCallId = msg.toolCallId, !toolCallId.isEmpty {
                        dict["tool_call_id"] = toolCallId
                    }
                    if let calls = msg.toolCalls, !calls.isEmpty {
                        let mappedCalls: [[String: Any]] = calls.map { call in
                            let parsedArgs = (try? JSONValue.parse(from: call.function.arguments))?.toSendableDictionary()
                            let argValue: Any = parsedArgs ?? call.function.arguments
                            return [
                                "id": call.id,
                                "type": call.type,
                                "function": [
                                    "name": call.function.name,
                                    "arguments": argValue
                                ] as [String: Any]
                            ]
                        }
                        dict["tool_calls"] = mappedCalls
                    }
                    return dict
                }

                let toolSpecs: [[String: Any]]? = (tools?.isEmpty == false) ? tools?.map { $0.toToolSpec() } : nil

                let lmInput: LMInput
                let controlMarkers = ["<|im_start|>", "<|turn>", "<start_of_turn>", "[INST]", "<bos>", "<|user|>", "<|assistant|>"]
                let hasAnyImages = (messages ?? []).contains(where: { ($0.images?.isEmpty == false) })

                if let sourceMessages = messages, !sourceMessages.isEmpty, hasAnyImages {
                    var chatMessages: [MLXLMCommon.Chat.Message] = []
                    for msg in sourceMessages {
                        let role: MLXLMCommon.Chat.Message.Role = switch msg.role.lowercased() {
                        case "system": .system
                        case "assistant": .assistant
                        case "tool": .tool
                        default: .user
                        }
                        var userImages: [UserInput.Image] = []
                        if let attachments = msg.images {
                            for attachment in attachments {
                                if let data = attachment.decodedData(), let ci = CIImage(data: data) {
                                    userImages.append(.ciImage(ci))
                                } else {
                                    throw MLXStationError.invalidState("Failed to decode image attachment for VLM inference")
                                }
                            }
                        }
                        chatMessages.append(
                            MLXLMCommon.Chat.Message(role: role, content: msg.content, images: userImages)
                        )
                    }
                    let userInput = UserInput(chat: chatMessages, tools: toolSpecs)
                    lmInput = try await context.processor.prepare(input: userInput)
                } else if let rawMessages, !rawMessages.isEmpty {
                    let userInput = UserInput(messages: rawMessages, tools: toolSpecs)
                    lmInput = try await context.processor.prepare(input: userInput)
                } else if controlMarkers.contains(where: { prompt.contains($0) }) {
                    let tokens = context.tokenizer.encode(text: prompt)
                    lmInput = LMInput(tokens: MLXArray(tokens))
                } else {
                    let userInput = UserInput(prompt: prompt, tools: toolSpecs)
                    lmInput = try await context.processor.prepare(input: userInput)
                }

                let promptTokenCount = lmInput.text.tokens.size
                let fullTokenIds = lmInput.text.tokens.asType(.int32).asArray(Int32.self).map(Int.init)
                var cache = context.model.newCache(parameters: finalGenParams)

                let cacheSetup = await Self.prepareDiskKVCache(
                    diskManager: diskCacheManagerRef,
                    enabled: parameters.promptCachingEnabled && !hasAnyImages,
                    cacheControlEnabled: parameters.cacheControlEnabled,
                    modelId: currentModelId,
                    adapterId: adapterPathRef,
                    parameters: parameters,
                    fullTokenIds: fullTokenIds,
                    cache: &cache,
                    fallbackInput: lmInput
                )

                let prefillStart = ContinuousClock.now
                var firstTokenTime: ContinuousClock.Instant?
                var lastTpsReportTime = prefillStart
                var generatedTokenCount = 0

                let iterator = try Self.makeTokenIterator(
                    context: context,
                    input: cacheSetup.evalInput,
                    cache: cache,
                    parameters: parameters,
                    finalGenParams: finalGenParams
                )

                let additionalEOSTokenIds = Set(
                    context.configuration.extraEOSTokens.compactMap {
                        context.tokenizer.convertTokenToId($0)
                    }
                )
                var detokenizer = NaiveStreamingDetokenizer(tokenizer: context.tokenizer)
                var accumulatedText = ""

                for tokenId in iterator {
                    if Task.isCancelled || abortFlagRef.get() {
                        break
                    }

                    if tokenId == context.tokenizer.unknownTokenId
                        || tokenId == context.tokenizer.eosTokenId
                        || additionalEOSTokenIds.contains(tokenId) {
                        break
                    }

                    let now = ContinuousClock.now
                    if firstTokenTime == nil {
                        firstTokenTime = now
                    }
                    generatedTokenCount += 1

                    detokenizer.append(token: tokenId)
                    if let chunk = detokenizer.next() {
                        if !stopSequences.isEmpty {
                            accumulatedText += chunk
                            if stopSequences.contains(where: { accumulatedText.contains($0) }) {
                                break
                            }
                        }

                        let genToken = streamer.processChunk(chunk, isFinished: false)
                        if let currentTps = genToken.tps,
                           let self,
                           lastTpsReportTime.duration(to: now) >= .milliseconds(100) {
                            lastTpsReportTime = now
                            Task { await self.updateGeneratingTPS(currentTps) }
                        }
                        continuation.yield(genToken)
                    }
                }

                Stream.gpu.synchronize()
                let finishTime = ContinuousClock.now

                let prefillSec: Double = {
                    guard let first = firstTokenTime else {
                        return Self.seconds(prefillStart.duration(to: finishTime))
                    }
                    return max(0.0001, Self.seconds(prefillStart.duration(to: first)))
                }()
                let decodeSec: Double = {
                    guard let first = firstTokenTime, generatedTokenCount > 1 else {
                        return max(0.0001, Self.seconds(prefillStart.duration(to: finishTime)))
                    }
                    return max(0.0001, Self.seconds(first.duration(to: finishTime)))
                }()

                var cacheCreationTokens = 0
                if !abortFlagRef.get(),
                   let persistKey = cacheSetup.keyToPersist,
                   let diskManager = diskCacheManagerRef,
                   cacheSetup.alignedCount > 0 {
                    cacheCreationTokens = await Self.persistDiskKVCache(
                        diskManager: diskManager,
                        key: persistKey,
                        modelId: currentModelId,
                        adapterId: adapterPathRef,
                        parameters: parameters,
                        alignedCount: cacheSetup.alignedCount,
                        cache: cache
                    )
                }

                metricsBox.promptTokens = promptTokenCount
                metricsBox.completionTokens = generatedTokenCount
                metricsBox.promptEvalTps = Double(promptTokenCount) / prefillSec
                metricsBox.generationTps = generatedTokenCount > 1
                    ? Double(generatedTokenCount - 1) / decodeSec
                    : (generatedTokenCount == 1 ? Double(1.0 / prefillSec) : 0.0)
                metricsBox.peakMemoryBytes = Int64(MLX.GPU.peakMemory)
                metricsBox.cachedPromptTokens = cacheSetup.readTokens
                metricsBox.cacheReadInputTokens = cacheSetup.readTokens
                metricsBox.cacheCreationInputTokens = cacheCreationTokens
            }

            if self.abortFlag.get() {
                continuation.finish(throwing: MLXStationError.generationAborted)
            } else if Task.isCancelled {
                continuation.finish(throwing: CancellationError())
            } else {
                let baseFinal = streamer.processChunk("", isFinished: true)
                let finalToken = GenerationToken(
                    text: "",
                    tokenIndex: baseFinal.tokenIndex,
                    isFirstToken: false,
                    ttftMs: baseFinal.ttftMs,
                    tps: metricsBox.generationTps,
                    isFinished: true,
                    promptTokens: metricsBox.promptTokens,
                    completionTokens: metricsBox.completionTokens,
                    promptEvalTps: metricsBox.promptEvalTps,
                    generationTps: metricsBox.generationTps,
                    peakMemoryBytes: metricsBox.peakMemoryBytes,
                    cachedPromptTokens: metricsBox.cachedPromptTokens > 0 ? metricsBox.cachedPromptTokens : nil,
                    cacheCreationInputTokens: metricsBox.cacheCreationInputTokens > 0 ? metricsBox.cacheCreationInputTokens : nil,
                    cacheReadInputTokens: metricsBox.cacheReadInputTokens > 0 ? metricsBox.cacheReadInputTokens : nil
                )
                continuation.yield(finalToken)
                continuation.finish()
            }
        } catch {
            continuation.finish(throwing: error)
        }

        if case .generating = self._status {
            self._status = .ready(modelId: currentModelId)
        }
        self.activeGenerationTask = nil
    }

    private struct DiskCacheSetup {
        let evalInput: LMInput
        let readTokens: Int
        let keyToPersist: String?
        let alignedCount: Int
    }

    private static func prepareDiskKVCache(
        diskManager: DiskKVCacheManager?,
        enabled: Bool,
        cacheControlEnabled: Bool,
        modelId: String,
        adapterId: String?,
        parameters: GenerationParameters,
        fullTokenIds: [Int],
        cache: inout [KVCache],
        fallbackInput: LMInput
    ) async -> DiskCacheSetup {
        guard enabled, let diskManager, fullTokenIds.count >= 256 else {
            return DiskCacheSetup(evalInput: fallbackInput, readTokens: 0, keyToPersist: nil, alignedCount: 0)
        }
        let boundary = cacheControlEnabled ? 1 : 256
        let keyInfo = DiskKVCacheManager.makeCacheKey(
            modelId: modelId,
            adapterId: adapterId,
            kvBits: parameters.kvBits,
            kvGroupSize: parameters.kvGroupSize,
            quantizedKVStart: parameters.quantizedKVStart,
            prefixTokens: fullTokenIds,
            blockBoundary: boundary
        )
        let usableCount = min(keyInfo.alignedTokenCount, max(0, fullTokenIds.count - 1))
        guard !keyInfo.key.isEmpty, usableCount > 0 else {
            return DiskCacheSetup(evalInput: fallbackInput, readTokens: 0, keyToPersist: nil, alignedCount: 0)
        }

        if let entry = try? await diskManager.lookup(key: keyInfo.key),
           entry.metadata.layerCount == cache.count,
           let loadedArrays = try? MLX.loadArrays(url: entry.safetensorsURL) {
            var restoredAll = true
            for layerIdx in 0..<cache.count {
                var layerState: [MLXArray] = []
                var tensorIdx = 0
                while let tensor = loadedArrays["l\(layerIdx)_t\(tensorIdx)"] {
                    layerState.append(tensor)
                    tensorIdx += 1
                }
                if layerState.isEmpty {
                    restoredAll = false
                    break
                }
                cache[layerIdx].state = layerState
                if layerIdx < entry.metadata.layerMetaStates.count {
                    cache[layerIdx].metaState = entry.metadata.layerMetaStates[layerIdx]
                }
            }
            if restoredAll {
                let remaining = Array(fullTokenIds[usableCount...])
                return DiskCacheSetup(
                    evalInput: LMInput(tokens: MLXArray(remaining)),
                    readTokens: usableCount,
                    keyToPersist: nil,
                    alignedCount: 0
                )
            }
        }

        return DiskCacheSetup(
            evalInput: fallbackInput,
            readTokens: 0,
            keyToPersist: keyInfo.key,
            alignedCount: usableCount
        )
    }

    private static func persistDiskKVCache(
        diskManager: DiskKVCacheManager,
        key: String,
        modelId: String,
        adapterId: String?,
        parameters: GenerationParameters,
        alignedCount: Int,
        cache: [KVCache]
    ) async -> Int {
        var arraysToSave: [String: MLXArray] = [:]
        var metaStates: [[String]] = []
        for layerIdx in 0..<cache.count {
            let layerState = cache[layerIdx].state
            for (tensorIdx, tensor) in layerState.enumerated() {
                arraysToSave["l\(layerIdx)_t\(tensorIdx)"] = tensor
            }
            metaStates.append(cache[layerIdx].metaState)
        }
        guard !arraysToSave.isEmpty,
              let targets = try? await diskManager.prepareWriteTarget(key: key, estimatedBytes: 0) else {
            return 0
        }
        do {
            try MLX.save(arrays: arraysToSave, url: targets.safetensorsURL)
            let meta = DiskKVCacheMetadata(
                key: key,
                modelId: modelId,
                adapterId: adapterId,
                kvBits: parameters.kvBits,
                kvGroupSize: parameters.kvGroupSize,
                quantizedKVStart: parameters.quantizedKVStart,
                tokenCount: alignedCount,
                byteSize: 0,
                layerCount: cache.count,
                layerMetaStates: metaStates,
                engineType: EngineType.nativeSwift.rawValue
            )
            try await diskManager.commitEntry(metadata: meta)
            return alignedCount
        } catch {
            try? FileManager.default.removeItem(at: targets.safetensorsURL)
            return 0
        }
    }

    private static func makeTokenIterator(
        context: ModelContext,
        input: LMInput,
        cache: [KVCache],
        parameters: GenerationParameters,
        finalGenParams: MLXLMCommon.GenerateParameters
    ) throws -> TokenIterator {
        let isStructuredJSON = (parameters.responseFormatType == "json_object" || parameters.responseFormatType == "json_schema")
        let useConstrainedJSON = isStructuredJSON
            && parameters.structuredDecodingMode != "repair_only"
            && JSONSchemaSupportChecker.isNativelySupported(schemaJSON: parameters.responseJsonSchema)

        guard useConstrainedJSON else {
            return try TokenIterator(
                input: input,
                model: context.model,
                cache: cache,
                parameters: finalGenParams
            )
        }

        var pieces: [String] = []
        pieces.reserveCapacity(32_768)
        var consecutiveNil = 0
        for id in 0..<262_144 {
            if let rawPiece = context.tokenizer.convertIdToToken(id) {
                consecutiveNil = 0
                pieces.append(rawPiece.replacingOccurrences(of: "▁", with: " ").replacingOccurrences(of: "Ġ", with: " "))
            } else {
                consecutiveNil += 1
                if consecutiveNil >= 64 { break }
                pieces.append("")
            }
        }
        var eosIds = Set(
            context.configuration.extraEOSTokens.compactMap {
                context.tokenizer.convertTokenToId($0)
            }
        )
        if let eosId = context.tokenizer.eosTokenId {
            eosIds.insert(eosId)
        }
        let jsonProc = StructuredJSONLogitProcessor(
            schemaJSON: parameters.responseJsonSchema,
            vocabPieces: pieces,
            eosTokenIds: eosIds
        )
        let composite = CompositeLogitProcessor(
            primary: finalGenParams.processor(),
            jsonProcessor: jsonProc
        )
        return try TokenIterator(
            input: input,
            model: context.model,
            cache: cache,
            processor: composite,
            sampler: finalGenParams.sampler(),
            prefillStepSize: finalGenParams.prefillStepSize,
            maxTokens: finalGenParams.maxTokens
        )
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + (Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0)
    }

    public func unloadModel() async throws {
        await abortGeneration()

        let hadModel = (loadedModelContainer != nil)
        loadedModelContainer = nil
        currentConfiguration = nil
        _status = .idle

        if hadModel {
            MLX.GPU.clearCache()
        }
    }

    public func clearCache() async {
        MLX.GPU.clearCache()
    }

    public func abortGeneration() async {
        abortFlag.set(true)
        let task = activeGenerationTask
        let modelId = currentConfiguration?.modelId

        task?.cancel()
        _ = await task?.value

        activeGenerationTask = nil
        if let modelId = modelId {
            _status = .ready(modelId: modelId)
        } else {
            _status = .idle
        }
    }

    public nonisolated func supportsContinuousBatching(modelId: String, hasImages: Bool) -> Bool {
        ContinuousBatchScheduler.supportsContinuousBatching(modelId: modelId, hasImages: hasImages)
    }

    /// Concurrent batch scheduling contract with strict per-request ID isolation
    /// and automatic sequential fallback for VLM / unsupported architectures.
    public nonisolated func generateBatched(
        requests: [(requestId: String, prompt: String, messages: [IPCMessage]?, parameters: GenerationParameters)],
        maxConcurrent: Int = 4
    ) -> AsyncThrowingStream<(requestId: String, token: GenerationToken), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let scheduler = ContinuousBatchScheduler()
                let currentId = (await self.currentConfiguration?.modelId) ?? ""
                let batchReqs = requests.map { req -> ContinuousBatchScheduler.BatchGenerationRequest in
                    let hasImages = req.messages?.contains(where: { !($0.images ?? []).isEmpty }) ?? false
                    return ContinuousBatchScheduler.BatchGenerationRequest(
                        requestId: req.requestId,
                        modelId: currentId,
                        prompt: req.prompt,
                        hasImages: hasImages,
                        streamProducer: {
                            var collected: [GenerationToken] = []
                            let stream = self.generate(
                                prompt: req.prompt,
                                messages: req.messages,
                                parameters: req.parameters
                            )
                            for try await token in stream {
                                collected.append(token)
                            }
                            return collected
                        }
                    )
                }

                do {
                    _ = try await scheduler.runConcurrentBatch(
                        requests: batchReqs,
                        maxConcurrent: maxConcurrent,
                        onToken: { requestId, token in
                            continuation.yield((requestId: requestId, token: token))
                        }
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

private final class SwiftMetricsBox: @unchecked Sendable {
    var promptTokens: Int = 0
    var completionTokens: Int = 0
    var promptEvalTps: Double = 0.0
    var generationTps: Double = 0.0
    var peakMemoryBytes: Int64 = 0
    var cachedPromptTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
}
