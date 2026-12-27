import Foundation
import Testing
@testable import MLXCore
@testable import MLXInference

final class MockBenchmarkEngine: InferenceEngine, @unchecked Sendable {
    let engineType: EngineType = .pythonMLX
    private(set) var status: EngineStatus = .idle
    var abortCalled = false
    var clearCacheCalledCount = 0
    var delayNanoseconds: UInt64 = 1_000_000
    var reportedGenerationTps: Double = 72.5
    var reportedCachedTokens: Int = 0

    func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws {
        status = .ready(modelId: configuration.modelId)
    }

    func generate(prompt: String, parameters: GenerationParameters) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: nil, tools: nil, parameters: parameters)
    }

    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        let delay = delayNanoseconds
        let genTps = reportedGenerationTps
        let cached = reportedCachedTokens
        return AsyncThrowingStream { continuation in
            Task {
                try? await Task.sleep(nanoseconds: delay)
                continuation.yield(GenerationToken(text: "Hello", tokenIndex: 0, isFirstToken: true, ttftMs: 50.0))
                try? await Task.sleep(nanoseconds: delay)
                continuation.yield(GenerationToken(text: " world", tokenIndex: 1, isFirstToken: false))
                continuation.yield(GenerationToken(
                    text: "",
                    tokenIndex: 2,
                    isFirstToken: false,
                    tps: genTps,
                    isFinished: true,
                    promptTokens: 40,
                    completionTokens: 2,
                    promptEvalTps: 800.0,
                    generationTps: genTps,
                    peakMemoryBytes: 2_500_000_000,
                    cachedPromptTokens: cached
                ))
                continuation.finish()
            }
        }
    }

    func unloadModel() async throws {
        status = .idle
    }

    func abortGeneration() async {
        abortCalled = true
    }

    func clearCache() async {
        clearCacheCalledCount += 1
    }
}

@Suite("Benchmark Runner Tests")
struct BenchmarkRunnerTests {
    private func setupEnvironment(tempModelName: String) async throws -> (
        DatabaseManager,
        StoragePoolManager,
        VolumeRepository,
        ModelProfileRepository,
        BenchmarkRepository,
        ModelLifecycleManager,
        InferenceRequestQueue,
        URL
    ) {
        let db = try DatabaseManager(inMemory: true)
        let volRepo = VolumeRepository(databaseManager: db)
        let profileRepo = ModelProfileRepository(databaseManager: db)
        let benchRepo = BenchmarkRepository(databaseManager: db)
        let poolManager = StoragePoolManager(volumeRepository: volRepo)
        let lifecycle = ModelLifecycleManager()
        let queue = InferenceRequestQueue()

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("bench_pool_\(UUID().uuidString)")
        let modelDir = tempRoot.appendingPathComponent(tempModelName)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        let pool = try await poolManager.registerPool(path: tempRoot, alias: "BenchPool", isDefault: true)
        try await poolManager.registerModel(
            id: "mlx-community/\(tempModelName)",
            storagePoolId: pool.id,
            relativePath: tempModelName,
            sizeBytes: 3_000_000_000,
            quantization: "4bit"
        )

        return (db, poolManager, volRepo, profileRepo, benchRepo, lifecycle, queue, tempRoot)
    }

    @Test func sequentialMultiModelBenchmarkPersistsMetricsAndReleasesQueue() async throws {
        let (_, poolManager, volRepo, profileRepo, benchRepo, lifecycle, queue, tempRoot) = try await setupEnvironment(tempModelName: "gemma-4-e2b-it-4bit")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let mock = MockBenchmarkEngine()
        mock.reportedGenerationTps = 84.2
        mock.reportedCachedTokens = 24

        let runner = BenchmarkRunner(
            storagePoolManager: poolManager,
            volumeRepository: volRepo,
            profileRepository: profileRepo,
            benchmarkRepository: benchRepo,
            lifecycleManager: lifecycle,
            requestQueue: queue,
            engineFactory: { _ in mock }
        )

        let options = BenchmarkRunOptions(
            suiteType: .multiTurnCache,
            maxTokens: 64,
            iterations: 2,
            includeWarmup: true
        )

        let (run, results) = try await runner.runBenchmark(
            modelIds: ["mlx-community/gemma-4-e2b-it-4bit", "mlx-community/missing-model"],
            options: options
        )

        #expect(results.count == 2)
        #expect(results[0].resultStatus == .completed)
        #expect(results[0].generationTps == 84.2)
        #expect(results[0].cachedPromptTokens == 24)
        #expect(results[0].peakMemoryBytes == 2_500_000_000)
        #expect(results[0].llmfitEstimatedTps != nil)
        #expect(results[1].resultStatus == .failed)

        let storedResults = try await benchRepo.fetchResults(forRunId: run.id)
        #expect(storedResults.count == 2)
        #expect(await queue.waitingCount == 0)
        #expect(await queue.isBusy == false)
    }

    @Test func cancellationDuringBenchmarkReleasesQueueGracefully() async throws {
        let (_, poolManager, volRepo, profileRepo, benchRepo, lifecycle, queue, tempRoot) = try await setupEnvironment(tempModelName: "slow-model")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let mock = MockBenchmarkEngine()
        mock.delayNanoseconds = 200_000_000 // 200ms per step

        let runner = BenchmarkRunner(
            storagePoolManager: poolManager,
            volumeRepository: volRepo,
            profileRepository: profileRepo,
            benchmarkRepository: benchRepo,
            lifecycleManager: lifecycle,
            requestQueue: queue,
            engineFactory: { _ in mock }
        )

        let task = Task {
            try await runner.runBenchmark(
                modelIds: ["mlx-community/slow-model"],
                options: BenchmarkRunOptions(suiteType: .quickSpeed, iterations: 4)
            )
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        await runner.cancel()
        task.cancel()

        let (_, results) = try await task.value
        #expect(results.count == 1)
        #expect(results[0].resultStatus == .cancelled)
        #expect(await queue.waitingCount == 0)
        #expect(await queue.isBusy == false)
    }
}
