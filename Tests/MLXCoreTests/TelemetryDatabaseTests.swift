import Foundation
import Testing
import GRDB
@testable import MLXCore

@Suite("Telemetry Database Tests")
struct TelemetryDatabaseTests {
    @Test func poolAndModelLifecycle() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let volumeRepo = VolumeRepository(databaseManager: dbManager)

        let poolId1 = UUID()
        let pool1Path = FileManager.default.temporaryDirectory.appendingPathComponent("pool1").path
        let pool1 = StoragePoolRecord(
            id: poolId1,
            path: pool1Path,
            alias: "Pool 1",
            isDefault: true
        )
        try await volumeRepo.insertPool(pool1)

        let poolId2 = UUID()
        let pool2Path = FileManager.default.temporaryDirectory.appendingPathComponent("pool2").path
        let pool2 = StoragePoolRecord(
            id: poolId2,
            path: pool2Path,
            alias: "Pool 2",
            isDefault: true
        )
        try await volumeRepo.insertPool(pool2)

        let fetchedPool1 = try await volumeRepo.getPool(id: poolId1)
        let fetchedPool2 = try await volumeRepo.getPool(id: poolId2)
        #expect(fetchedPool1?.isDefault == false)
        #expect(fetchedPool2?.isDefault == true)

        let defaultPool = try await volumeRepo.getDefaultPool()
        #expect(defaultPool?.id == poolId2)

        let model = RegisteredModelRecord(
            id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            storagePoolId: poolId2,
            relativePath: "qwen-coder-32b",
            sizeBytes: 19_000_000_000,
            quantization: "4bit",
            contextLength: 32768
        )
        try await volumeRepo.insertModel(model)

        let fetchedModel = try await volumeRepo.getModel(id: model.id)
        #expect(fetchedModel != nil)
        #expect(fetchedModel?.storagePoolId == poolId2)
        #expect(fetchedModel?.sizeBytes == 19_000_000_000)

        let poolModels = try await volumeRepo.getModels(forPoolId: poolId2)
        #expect(poolModels.count == 1)

        try await volumeRepo.deletePool(id: poolId2)
        let deletedModel = try await volumeRepo.getModel(id: model.id)
        #expect(deletedModel == nil)

        await dbManager.shutdown()
    }

    @Test func requestTelemetryAndAggregations() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let requestRepo = RequestLogRepository(databaseManager: dbManager)

        let now = Date()
        let record1 = RequestTelemetryRecord(
            id: UUID(),
            timestamp: now.addingTimeInterval(-60),
            modelId: "model-a",
            clientApp: "local-api",
            promptTokens: 100,
            completionTokens: 200,
            ttftMs: 45.0,
            generationTps: 50.0,
            totalDurationMs: 4000.0,
            peakMemoryBytes: 8_000_000_000,
            engineType: "native_swift"
        )
        let record2 = RequestTelemetryRecord(
            id: UUID(),
            timestamp: now.addingTimeInterval(-30),
            modelId: "model-a",
            clientApp: "local-api",
            promptTokens: 300,
            completionTokens: 100,
            ttftMs: 55.0,
            generationTps: 70.0,
            totalDurationMs: 2000.0,
            peakMemoryBytes: 8_500_000_000,
            engineType: "native_swift"
        )
        let record3 = RequestTelemetryRecord(
            id: UUID(),
            timestamp: now,
            modelId: "model-b",
            clientApp: "cli",
            promptTokens: 50,
            completionTokens: 50,
            ttftMs: 30.0,
            generationTps: 90.0,
            totalDurationMs: 1000.0,
            peakMemoryBytes: 4_000_000_000,
            engineType: "python_mlx"
        )

        try await requestRepo.insert(record1)
        try await requestRepo.insert(record2)
        try await requestRepo.insert(record3)

        let overallAvg = try await requestRepo.averageTPS()
        #expect(abs(overallAvg - 70.0) < 0.1)

        let modelAAvg = try await requestRepo.averageTPS(forModel: "model-a")
        #expect(abs(modelAAvg - 60.0) < 0.1)

        let dist = try await requestRepo.tokenDistribution()
        #expect(dist.totalPromptTokens == 450)
        #expect(dist.totalCompletionTokens == 350)
        #expect(dist.totalTokens == 800)
        #expect(dist.requestCount == 3)

        let appUsages = try await requestRepo.usageByClientApp()
        #expect(appUsages.count == 2)
        let apiUsage = appUsages.first(where: { $0.clientApp == "local-api" })
        #expect(apiUsage != nil)
        #expect(apiUsage?.requestCount == 2)
        #expect(apiUsage?.totalPromptTokens == 400)
        #expect(apiUsage?.totalCompletionTokens == 300)

        let modelUsages = try await requestRepo.usageByModel()
        #expect(modelUsages.count == 2)
        let modelAUsage = modelUsages.first(where: { $0.modelId == "model-a" })
        #expect(modelAUsage?.requestCount == 2)
        #expect(modelAUsage?.totalPromptTokens == 400)
        #expect(modelAUsage?.totalCompletionTokens == 300)
        #expect(modelAUsage?.totalTokens == 700)

        let recent = try await requestRepo.fetchRecent(limit: 2)
        #expect(recent.count == 2)
        #expect(recent.first?.id == record3.id)

        await dbManager.shutdown()
    }
}
