import Foundation
import MLXCore

public enum BenchmarkStage: String, Sendable, Codable {
    case loading
    case warmup
    case runningIteration
    case completed
    case failed
    case cancelled
}

public struct BenchmarkProgressUpdate: Sendable {
    public let runId: String
    public let modelId: String
    public let modelIndex: Int
    public let totalModels: Int
    public let iteration: Int
    public let totalIterations: Int
    public let stage: BenchmarkStage
    public let liveTps: Double
    public let liveTtftMs: Double?
    public let message: String?

    public init(
        runId: String,
        modelId: String,
        modelIndex: Int,
        totalModels: Int,
        iteration: Int,
        totalIterations: Int,
        stage: BenchmarkStage,
        liveTps: Double = 0,
        liveTtftMs: Double? = nil,
        message: String? = nil
    ) {
        self.runId = runId
        self.modelId = modelId
        self.modelIndex = modelIndex
        self.totalModels = totalModels
        self.iteration = iteration
        self.totalIterations = totalIterations
        self.stage = stage
        self.liveTps = liveTps
        self.liveTtftMs = liveTtftMs
        self.message = message
    }
}

public struct BenchmarkRunOptions: Sendable {
    public var runName: String
    public var suiteType: BenchmarkSuiteType
    public var customPrompt: String
    public var maxTokens: Int
    public var iterations: Int
    public var includeWarmup: Bool
    public var seed: UInt64?
    public var useModelProfiles: Bool
    public var profileLabel: String
    public var overrideEngine: PreferredEngineOption?
    public var overridePromptCaching: Bool?
    public var overrideKVBits: Int?
    public var overrideDraftModelId: String?

    public init(
        runName: String = "",
        suiteType: BenchmarkSuiteType = .quickSpeed,
        customPrompt: String = "",
        maxTokens: Int = 128,
        iterations: Int = 3,
        includeWarmup: Bool = true,
        seed: UInt64? = 42,
        useModelProfiles: Bool = true,
        profileLabel: String = "Default",
        overrideEngine: PreferredEngineOption? = nil,
        overridePromptCaching: Bool? = nil,
        overrideKVBits: Int? = nil,
        overrideDraftModelId: String? = nil
    ) {
        self.runName = runName
        self.suiteType = suiteType
        self.customPrompt = customPrompt
        self.maxTokens = min(max(maxTokens, 1), 8192)
        self.iterations = min(max(iterations, 1), 5)
        self.includeWarmup = includeWarmup
        self.seed = seed
        self.useModelProfiles = useModelProfiles
        self.profileLabel = profileLabel.isEmpty ? "Default" : profileLabel
        self.overrideEngine = overrideEngine
        self.overridePromptCaching = overridePromptCaching
        self.overrideKVBits = overrideKVBits
        self.overrideDraftModelId = overrideDraftModelId
    }
}

public enum BenchmarkPromptScenario {
    public static func messagesAndPrompt(
        for suite: BenchmarkSuiteType,
        customPrompt: String
    ) -> (turn1Messages: [IPCMessage], turn2Messages: [IPCMessage]?, displayPrompt: String, defaultMaxTokens: Int) {
        switch suite {
        case .quickSpeed:
            let p = "Explain in clear, structured prose how Apple Silicon unified memory improves local LLM inference latency and throughput."
            return ([IPCMessage(role: "user", content: p)], nil, p, 128)

        case .prefillStress:
            let block = "System architecture module specification: Unified memory pools share physical DRAM pages across CPU, GPU, and Neural Engine without host-to-device DMA copies. Quantized 4-bit affine weight packing aligns blocks of 64 elements with per-group scale and bias tensors to maximize Metal SIMD threadgroup throughput during matrix-vector and matrix-matrix evaluation. "
            let longContext = String(repeating: block, count: 16)
            let p = longContext + "\nSummarize the three main hardware bottlenecks described above in 3 concise bullet points."
            return ([IPCMessage(role: "user", content: p)], nil, p, 64)

        case .multiTurnCache:
            let sys = "You are an Apple Silicon systems performance engineer. Always answer concisely with technical accuracy. Context reference: " + String(repeating: "KV cache reuse avoids recomputing key and value projections for unchanged prefix tokens in multi-turn agent loops. ", count: 8)
            let t1 = [
                IPCMessage(role: "system", content: sys),
                IPCMessage(role: "user", content: "List 2 benefits of prefix caching in 2 short sentences.")
            ]
            let t2 = [
                IPCMessage(role: "system", content: sys),
                IPCMessage(role: "user", content: "List 2 benefits of prefix caching in 2 short sentences."),
                IPCMessage(role: "assistant", content: "Prefix caching cuts time-to-first-token by reusing computed KV tensors for identical leading tokens. It also lowers GPU compute load during multi-turn conversations."),
                IPCMessage(role: "user", content: "Now list 2 edge cases when prefix caching must be invalidated or trimmed.")
            ]
            return (t1, t2, sys, 128)

        case .coding:
            let p = "Write a clean, thread-safe Swift actor implementing an LRU cache with generic Hashable keys, capacity eviction, and O(1) lookup. Include only the code and brief inline explanations."
            return ([IPCMessage(role: "user", content: p)], nil, p, 256)

        case .sustained:
            let p = "Write a comprehensive engineering guide covering transformer inference optimization on Apple Silicon: prefill vs decode phases, memory bandwidth roofline, KV cache quantization, speculative decoding with draft models, and batching trade-offs."
            return ([IPCMessage(role: "user", content: p)], nil, p, 512)

        case .custom:
            let trimmed = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = trimmed.isEmpty ? "Explain the difference between latency and throughput in LLM inference." : trimmed
            return ([IPCMessage(role: "user", content: effective)], nil, effective, 128)
        }
    }
}

public actor BenchmarkRunner {
    public typealias EngineFactory = @Sendable (EngineType) -> any InferenceEngine

    private let storagePoolManager: StoragePoolManager
    private let volumeRepository: VolumeRepository
    private let profileRepository: ModelProfileRepository
    private let benchmarkRepository: BenchmarkRepository
    private let lifecycleManager: ModelLifecycleManager
    private let requestQueue: InferenceRequestQueue
    private let resourceMonitor: SystemResourceMonitor
    private let estimator: LLMFitEstimator
    private let engineFactory: EngineFactory

    private var activeEngine: (any InferenceEngine)?
    private var cancelRequested: Bool = false

    public init(
        storagePoolManager: StoragePoolManager,
        volumeRepository: VolumeRepository,
        profileRepository: ModelProfileRepository,
        benchmarkRepository: BenchmarkRepository,
        lifecycleManager: ModelLifecycleManager,
        requestQueue: InferenceRequestQueue,
        resourceMonitor: SystemResourceMonitor = SystemResourceMonitor(),
        estimator: LLMFitEstimator = LLMFitEstimator(),
        engineFactory: @escaping EngineFactory
    ) {
        self.storagePoolManager = storagePoolManager
        self.volumeRepository = volumeRepository
        self.profileRepository = profileRepository
        self.benchmarkRepository = benchmarkRepository
        self.lifecycleManager = lifecycleManager
        self.requestQueue = requestQueue
        self.resourceMonitor = resourceMonitor
        self.estimator = estimator
        self.engineFactory = engineFactory
    }

    public func cancel() async {
        cancelRequested = true
        if let engine = activeEngine {
            await engine.abortGeneration()
        }
    }

    public func runBenchmark(
        modelIds: [String],
        options: BenchmarkRunOptions,
        hardware: HardwareProfile = HardwareProfileDetector.detect(),
        onProgress: (@Sendable (BenchmarkProgressUpdate) -> Void)? = nil
    ) async throws -> (run: BenchmarkRunRecord, results: [BenchmarkResultRecord]) {
        cancelRequested = false
        let scenario = BenchmarkPromptScenario.messagesAndPrompt(
            for: options.suiteType,
            customPrompt: options.customPrompt
        )
        let effectiveMaxTokens = options.maxTokens > 0 ? options.maxTokens : scenario.defaultMaxTokens
        let runTitle = options.runName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(options.suiteType.rawValue) (\(modelIds.count) models)"
            : options.runName

        let runRecord = BenchmarkRunRecord(
            name: runTitle,
            suiteType: options.suiteType,
            promptText: String(scenario.displayPrompt.prefix(2000)),
            iterations: options.iterations,
            maxTokens: effectiveMaxTokens,
            hardwareSummary: hardware.summary
        )
        try await benchmarkRepository.saveRun(runRecord)

        let calibration = (try? await benchmarkRepository.calibrationFactor()) ?? 1.0
        var results: [BenchmarkResultRecord] = []

        for (idx, modelId) in modelIds.enumerated() {
            if Task.isCancelled || cancelRequested {
                let cancelled = BenchmarkResultRecord(
                    runId: runRecord.id,
                    modelId: modelId,
                    engineType: "cancelled",
                    profileLabel: options.profileLabel,
                    status: .cancelled,
                    errorMessage: "Cancelled before starting"
                )
                try? await benchmarkRepository.saveResult(cancelled)
                results.append(cancelled)
                continue
            }

            let result = await runSingleModel(
                runId: runRecord.id,
                modelId: modelId,
                modelIndex: idx,
                totalModels: modelIds.count,
                options: options,
                effectiveMaxTokens: effectiveMaxTokens,
                scenario: scenario,
                hardware: hardware,
                calibration: calibration,
                onProgress: onProgress
            )
            try? await benchmarkRepository.saveResult(result)
            results.append(result)
        }

        return (runRecord, results)
    }

    private func runSingleModel(
        runId: String,
        modelId: String,
        modelIndex: Int,
        totalModels: Int,
        options: BenchmarkRunOptions,
        effectiveMaxTokens: Int,
        scenario: (turn1Messages: [IPCMessage], turn2Messages: [IPCMessage]?, displayPrompt: String, defaultMaxTokens: Int),
        hardware: HardwareProfile,
        calibration: Double,
        onProgress: (@Sendable (BenchmarkProgressUpdate) -> Void)?
    ) async -> BenchmarkResultRecord {
        let report: @Sendable (Int, BenchmarkStage, Double, Double?, String?) -> Void = { iter, stage, tps, ttft, msg in
            onProgress?(BenchmarkProgressUpdate(
                runId: runId,
                modelId: modelId,
                modelIndex: modelIndex,
                totalModels: totalModels,
                iteration: iter,
                totalIterations: options.iterations,
                stage: stage,
                liveTps: tps,
                liveTtftMs: ttft,
                message: msg
            ))
        }

        var profile = options.useModelProfiles
            ? ((try? await profileRepository.getProfile(forModelId: modelId)) ?? .defaultProfile(forModelId: modelId))
            : .defaultProfile(forModelId: modelId)

        if let ovEngine = options.overrideEngine {
            profile.preferredEngineOption = ovEngine
        }
        if let ovCache = options.overridePromptCaching {
            profile.promptCachingEnabled = ovCache
        }
        if let ovKV = options.overrideKVBits {
            profile.kvBits = ovKV == 0 ? nil : ovKV
        }
        if let ovDraft = options.overrideDraftModelId {
            profile.draftModelId = ovDraft.isEmpty ? nil : ovDraft
        }
        profile = profile.sanitized()

        let registeredModel = try? await volumeRepository.getModel(id: modelId)
        let estimate = estimator.estimate(
            modelId: modelId,
            sizeBytes: registeredModel?.sizeBytes,
            quantization: registeredModel?.quantization,
            contextLength: profile.contextLength ?? 8192,
            kvBits: profile.kvBits,
            hardware: hardware,
            calibrationMultiplier: calibration
        )

        var ticket: InferenceRequestQueue.Ticket?
        var selectedEngineType: EngineType = .nativeSwift

        do {
            let modelURL = try await storagePoolManager.resolveModelPath(modelId: modelId)
            let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: modelURL)

            switch profile.preferredEngineOption {
            case .auto:
                selectedEngineType = compatibility.recommendedEngine
            case .nativeSwift:
                selectedEngineType = .nativeSwift
            case .pythonMLX:
                selectedEngineType = .pythonMLX
            }

            // Speculative decoding requires python_mlx runner
            var draftURL: URL?
            if let draftId = profile.draftModelId, !draftId.isEmpty {
                draftURL = try? await storagePoolManager.resolveModelPath(modelId: draftId)
                if draftURL != nil {
                    selectedEngineType = .pythonMLX
                }
            }

            let snapshotData = (try? JSONEncoder().encode(profile)) ?? Data()
            let snapshotJSON = String(data: snapshotData, encoding: .utf8) ?? "{}"

            ticket = try await requestQueue.acquire()

            report(0, .loading, 0, nil, "Loading model...")
            let loadStart = ContinuousClock.now
            var engine = engineFactory(selectedEngineType)
            self.activeEngine = engine

            let modelConfig = ModelConfiguration(
                modelId: modelId,
                contextLength: profile.contextLength ?? 32768,
                quantization: registeredModel?.quantization,
                draftModelURL: draftURL,
                draftModelId: profile.draftModelId,
                warmupOnLoad: options.includeWarmup && profile.warmupOnLoad,
                wiredMemoryLimitEnabled: profile.wiredMemoryLimitEnabled,
                promptCachingEnabled: profile.promptCachingEnabled
            )

            await lifecycleManager.beginLoading(modelId: modelId)
            do {
                try await engine.loadModel(from: modelURL, configuration: modelConfig)
            } catch {
                let errDesc = error.localizedDescription
                let isUnsupported = errDesc.contains("Unsupported model type") || errDesc.contains("unsupportedModelType")
                if selectedEngineType == .nativeSwift && isUnsupported {
                    selectedEngineType = .pythonMLX
                    engine = engineFactory(.pythonMLX)
                    self.activeEngine = engine
                    try await engine.loadModel(from: modelURL, configuration: modelConfig)
                } else {
                    throw error
                }
            }
            await lifecycleManager.finishLoading(modelId: modelId)
            let loadTimeMs = Self.elapsedMs(from: loadStart)

            var genParams = GenerationParameters(profile: profile, fallbackContextLength: 32768)
            genParams.maxTokens = effectiveMaxTokens
            if let seed = options.seed {
                genParams.seed = seed
            }
            genParams = genParams.sanitized()

            if options.includeWarmup && !modelConfig.warmupOnLoad {
                report(0, .warmup, 0, nil, "Warming up Metal kernels...")
                var warmParams = genParams
                warmParams.maxTokens = 2
                for try await _ in engine.generate(prompt: "hi", messages: [IPCMessage(role: "user", content: "hi")], parameters: warmParams) {
                    if Task.isCancelled || cancelRequested { break }
                }
            }

            var ttftSamples: [Double] = []
            var decodeTpsSamples: [Double] = []
            var promptTpsSamples: [Double] = []
            var e2eTpsSamples: [Double] = []
            var interTokenLatenciesMs: [Double] = []
            var lastPromptTokens = 0
            var lastCompletionTokens = 0
            var maxPeakMemory: Int64 = 0
            var maxCachedPromptTokens = 0
            var totalAcceptedDraft = 0
            var totalDraftEligible = 0

            for iter in 1...options.iterations {
                if Task.isCancelled || cancelRequested {
                    try? await engine.unloadModel()
                    try? await lifecycleManager.evictCurrentModel()
                    self.activeEngine = nil
                    if let t = ticket { await requestQueue.release(t) }
                    report(iter, .cancelled, 0, nil, "Cancelled")
                    return BenchmarkResultRecord(
                        runId: runId,
                        modelId: modelId,
                        engineType: selectedEngineType.rawValue,
                        profileLabel: options.profileLabel,
                        configSnapshotJSON: snapshotJSON,
                        loadTimeMs: loadTimeMs,
                        llmfitEstimatedTps: estimate.estimatedTps,
                        llmfitFitTier: estimate.fitTier.rawValue,
                        status: .cancelled,
                        errorMessage: "Benchmark cancelled by user"
                    )
                }

                let sysMetrics = resourceMonitor.currentMetrics()
                if sysMetrics.isUnderMemoryPressure {
                    await engine.clearCache()
                }

                report(iter, .runningIteration, 0, nil, "Iteration \(iter)/\(options.iterations)")

                if options.suiteType == .multiTurnCache, let turn2 = scenario.turn2Messages {
                    // Turn 1 populates the prefix cache; Turn 2 measures cache-hit performance
                    await engine.clearCache()
                    for try await _ in engine.generate(prompt: scenario.displayPrompt, messages: scenario.turn1Messages, parameters: genParams) {
                        if Task.isCancelled || cancelRequested { break }
                    }
                    let sample = try await measureSingleIteration(
                        engine: engine,
                        prompt: scenario.displayPrompt,
                        messages: turn2,
                        parameters: genParams,
                        onToken: { liveTps, liveTtft in
                            report(iter, .runningIteration, liveTps, liveTtft, nil)
                        }
                    )
                    ttftSamples.append(sample.ttftMs)
                    decodeTpsSamples.append(sample.decodeTps)
                    promptTpsSamples.append(sample.promptEvalTps)
                    e2eTpsSamples.append(sample.endToEndTps)
                    interTokenLatenciesMs.append(contentsOf: sample.itlMs)
                    lastPromptTokens = sample.promptTokens
                    lastCompletionTokens = sample.completionTokens
                    maxPeakMemory = max(maxPeakMemory, sample.peakMemoryBytes)
                    maxCachedPromptTokens = max(maxCachedPromptTokens, sample.cachedPromptTokens)
                    totalAcceptedDraft += sample.acceptedDraftTokens
                    totalDraftEligible += sample.totalDraftTokens
                } else {
                    if !genParams.promptCachingEnabled {
                        await engine.clearCache()
                    }
                    let sample = try await measureSingleIteration(
                        engine: engine,
                        prompt: scenario.displayPrompt,
                        messages: scenario.turn1Messages,
                        parameters: genParams,
                        onToken: { liveTps, liveTtft in
                            report(iter, .runningIteration, liveTps, liveTtft, nil)
                        }
                    )
                    ttftSamples.append(sample.ttftMs)
                    decodeTpsSamples.append(sample.decodeTps)
                    promptTpsSamples.append(sample.promptEvalTps)
                    e2eTpsSamples.append(sample.endToEndTps)
                    interTokenLatenciesMs.append(contentsOf: sample.itlMs)
                    lastPromptTokens = sample.promptTokens
                    lastCompletionTokens = sample.completionTokens
                    maxPeakMemory = max(maxPeakMemory, sample.peakMemoryBytes)
                    maxCachedPromptTokens = max(maxCachedPromptTokens, sample.cachedPromptTokens)
                    totalAcceptedDraft += sample.acceptedDraftTokens
                    totalDraftEligible += sample.totalDraftTokens
                }
            }

            try? await engine.unloadModel()
            try? await lifecycleManager.evictCurrentModel()
            self.activeEngine = nil
            if let t = ticket { await requestQueue.release(t) }
            ticket = nil

            let medianTtft = Self.median(ttftSamples)
            let medianDecodeTps = Self.median(decodeTpsSamples)
            let p95DecodeTps = Self.percentile(decodeTpsSamples, q: 0.95)
            let stdDecodeTps = Self.stddev(decodeTpsSamples)
            let medianPromptTps = Self.median(promptTpsSamples)
            let medianE2ETps = Self.median(e2eTpsSamples)
            let avgItl = interTokenLatenciesMs.isEmpty
                ? (medianDecodeTps > 0 ? 1000.0 / medianDecodeTps : 0.0)
                : (interTokenLatenciesMs.reduce(0, +) / Double(interTokenLatenciesMs.count))
            let p95Itl = interTokenLatenciesMs.isEmpty
                ? avgItl
                : Self.percentile(interTokenLatenciesMs, q: 0.95)
            let acceptRate: Double? = totalDraftEligible > 0
                ? Double(totalAcceptedDraft) / Double(totalDraftEligible)
                : nil

            if maxPeakMemory == 0 {
                maxPeakMemory = Int64(resourceMonitor.currentMetrics().appAllocatedMemoryBytes)
            }

            let thermalMonitor = ThermalPowerMonitor()
            let avgPowerWatts = await thermalMonitor.sampleAveragePowerWatts(durationSeconds: 0.1)
            let tokensPerWatt: Double? = avgPowerWatts.flatMap { w in w > 0 ? medianDecodeTps / w : nil }

            report(options.iterations, .completed, medianDecodeTps, medianTtft, "Completed")

            return BenchmarkResultRecord(
                runId: runId,
                modelId: modelId,
                engineType: selectedEngineType.rawValue,
                profileLabel: options.profileLabel,
                configSnapshotJSON: snapshotJSON,
                loadTimeMs: loadTimeMs,
                ttftMs: medianTtft,
                ttftMinMs: ttftSamples.min() ?? medianTtft,
                ttftMaxMs: ttftSamples.max() ?? medianTtft,
                promptTokens: lastPromptTokens,
                promptEvalTps: medianPromptTps,
                completionTokens: lastCompletionTokens,
                generationTps: medianDecodeTps,
                generationTpsP95: p95DecodeTps,
                generationTpsStddev: stdDecodeTps,
                endToEndTps: medianE2ETps,
                interTokenLatencyMs: avgItl,
                interTokenLatencyP95Ms: p95Itl,
                peakMemoryBytes: maxPeakMemory,
                cachedPromptTokens: maxCachedPromptTokens,
                speculativeAcceptanceRate: acceptRate,
                llmfitEstimatedTps: estimate.estimatedTps,
                llmfitFitTier: estimate.fitTier.rawValue,
                avgPowerWatts: avgPowerWatts,
                tokensPerWatt: tokensPerWatt,
                status: .completed
            )
        } catch {
            if let engine = activeEngine {
                await engine.abortGeneration()
                try? await engine.unloadModel()
            }
            try? await lifecycleManager.evictCurrentModel()
            self.activeEngine = nil
            if let t = ticket { await requestQueue.release(t) }

            let isCancelled = (error is CancellationError) || cancelRequested
            let status: BenchmarkResultStatus = isCancelled ? .cancelled : .failed
            report(0, isCancelled ? .cancelled : .failed, 0, nil, error.localizedDescription)

            return BenchmarkResultRecord(
                runId: runId,
                modelId: modelId,
                engineType: selectedEngineType.rawValue,
                profileLabel: options.profileLabel,
                llmfitEstimatedTps: estimate.estimatedTps,
                llmfitFitTier: estimate.fitTier.rawValue,
                status: status,
                errorMessage: error.localizedDescription
            )
        }
    }

    private struct IterationSample {
        let ttftMs: Double
        let promptTokens: Int
        let completionTokens: Int
        let promptEvalTps: Double
        let decodeTps: Double
        let endToEndTps: Double
        let itlMs: [Double]
        let peakMemoryBytes: Int64
        let cachedPromptTokens: Int
        let acceptedDraftTokens: Int
        let totalDraftTokens: Int
    }

    private func measureSingleIteration(
        engine: any InferenceEngine,
        prompt: String,
        messages: [IPCMessage],
        parameters: GenerationParameters,
        onToken: @Sendable (Double, Double?) -> Void
    ) async throws -> IterationSample {
        let start = ContinuousClock.now
        var firstTokenInstant: ContinuousClock.Instant?
        var prevTokenInstant: ContinuousClock.Instant?
        var ttftMs: Double = 0
        var chunkCount = 0
        var itlList: [Double] = []

        var enginePromptTokens: Int?
        var engineCompletionTokens: Int?
        var enginePromptEvalTps: Double?
        var engineGenerationTps: Double?
        var enginePeakMemory: Int64 = 0
        var cachedTokens = 0
        var acceptedDraft = 0
        var totalDraft = 0

        let stream = engine.generate(prompt: prompt, messages: messages, parameters: parameters)
        for try await token in stream {
            if Task.isCancelled || cancelRequested {
                throw CancellationError()
            }

            let now = ContinuousClock.now
            if firstTokenInstant == nil && (!token.text.isEmpty || token.isFirstToken) {
                firstTokenInstant = now
                ttftMs = token.ttftMs ?? Self.elapsedMs(from: start, to: now)
            } else if let prev = prevTokenInstant, !token.text.isEmpty {
                itlList.append(Self.elapsedMs(from: prev, to: now))
            }

            if !token.text.isEmpty {
                chunkCount += 1
                prevTokenInstant = now
            }

            if let pt = token.promptTokens { enginePromptTokens = pt }
            if let ct = token.completionTokens { engineCompletionTokens = ct }
            if let ptps = token.promptEvalTps { enginePromptEvalTps = ptps }
            if let gtps = token.generationTps { engineGenerationTps = gtps }
            if let mem = token.peakMemoryBytes, mem > enginePeakMemory { enginePeakMemory = mem }
            if let cached = token.cachedPromptTokens { cachedTokens = max(cachedTokens, cached) }
            if let acc = token.acceptedDraftTokens { acceptedDraft = acc }
            if let tot = token.totalDraftTokens { totalDraft = tot }

            let liveDecodeTps: Double
            if let gtps = token.generationTps, gtps > 0 {
                liveDecodeTps = gtps
            } else if let first = firstTokenInstant, chunkCount > 1 {
                let sec = max(0.0001, Self.elapsedMs(from: first, to: now) / 1000.0)
                liveDecodeTps = Double(chunkCount - 1) / sec
            } else {
                liveDecodeTps = token.tps ?? 0
            }
            onToken(liveDecodeTps, firstTokenInstant != nil ? ttftMs : nil)
        }

        let end = ContinuousClock.now
        let totalSec = max(0.0001, Self.elapsedMs(from: start, to: end) / 1000.0)
        let completionCount = max(engineCompletionTokens ?? chunkCount, chunkCount)
        let promptCount = enginePromptTokens ?? max(1, prompt.utf8.count / 4)

        let decodeSec: Double = {
            if let first = firstTokenInstant {
                return max(0.0001, Self.elapsedMs(from: first, to: end) / 1000.0)
            }
            return totalSec
        }()

        let finalDecodeTps: Double
        if let gtps = engineGenerationTps, gtps > 0 {
            finalDecodeTps = gtps
        } else if completionCount > 1 {
            finalDecodeTps = Double(completionCount - 1) / decodeSec
        } else if completionCount == 1 {
            finalDecodeTps = 1.0 / totalSec
        } else {
            finalDecodeTps = 0.0
        }

        let finalPromptTps: Double
        if let ptps = enginePromptEvalTps, ptps > 0 {
            finalPromptTps = ptps
        } else if ttftMs > 0 {
            finalPromptTps = Double(promptCount) / (ttftMs / 1000.0)
        } else {
            finalPromptTps = 0.0
        }

        let e2eTps = completionCount > 0 ? Double(completionCount) / totalSec : 0.0

        return IterationSample(
            ttftMs: ttftMs,
            promptTokens: promptCount,
            completionTokens: completionCount,
            promptEvalTps: finalPromptTps,
            decodeTps: finalDecodeTps,
            endToEndTps: e2eTps,
            itlMs: itlList,
            peakMemoryBytes: enginePeakMemory,
            cachedPromptTokens: cachedTokens,
            acceptedDraftTokens: acceptedDraft,
            totalDraftTokens: totalDraft
        )
    }

    private static func elapsedMs(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant = .now) -> Double {
        let d = start.duration(to: end)
        let sec = Double(d.components.seconds)
        let atto = Double(d.components.attoseconds)
        return (sec * 1000.0) + (atto / 1_000_000_000_000_000.0)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    private static func percentile(_ values: [Double], q: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let idx = min(sorted.count - 1, max(0, Int(ceil(q * Double(sorted.count))) - 1))
        return sorted[idx]
    }

    private static func stddev(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)
        return sqrt(variance)
    }
}
