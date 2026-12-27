import Foundation
import Testing
@testable import MLXCore

@Suite("Storage Pool Manager Tests")
struct StoragePoolManagerTests {
    @Test func registerPoolAndListVolumes() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let volumeRepo = VolumeRepository(databaseManager: dbManager)
        let poolManager = StoragePoolManager(volumeRepository: volumeRepo)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let volume = try await poolManager.registerPool(path: tempDir, alias: "Temp Pool", isDefault: true)
        #expect(volume.alias == "Temp Pool")
        #expect(volume.isDefault == true)
        #expect(volume.isAvailable == true)
        #expect(volume.totalSpaceBytes > 0)
        #expect(volume.freeSpaceBytes > 0)

        let volumes = try await poolManager.listVolumes()
        #expect(volumes.count == 1)
        #expect(volumes.first?.id == volume.id)

        await dbManager.shutdown()
    }

    @Test func canFitModel() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let volumeRepo = VolumeRepository(databaseManager: dbManager)
        let poolManager = StoragePoolManager(volumeRepository: volumeRepo)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let volume = try await poolManager.registerPool(path: tempDir, alias: "Temp Pool", isDefault: true)

        let smallSize: Int64 = 1024 * 1024
        let (canFitSmall, chosenPoolSmall) = try await poolManager.canFitModel(sizeBytes: smallSize)
        #expect(canFitSmall == true)
        #expect(chosenPoolSmall.id == volume.id)

        let hugeSize: Int64 = Int64.max - StoragePoolManager.safetyBufferBytes - 1000
        let (canFitHuge, _) = try await poolManager.canFitModel(sizeBytes: hugeSize)
        #expect(canFitHuge == false)

        await dbManager.shutdown()
    }

    @Test func resolveModelPath() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let volumeRepo = VolumeRepository(databaseManager: dbManager)
        let poolManager = StoragePoolManager(volumeRepository: volumeRepo)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let volume = try await poolManager.registerPool(path: tempDir, alias: "Temp Pool", isDefault: true)

        let modelFileName = "weights.safetensors"
        let modelFileURL = tempDir.appendingPathComponent(modelFileName)
        try Data("weights".utf8).write(to: modelFileURL)

        let modelId = "mlx-community/test-model"
        try await poolManager.registerModel(
            id: modelId,
            storagePoolId: volume.id,
            relativePath: modelFileName,
            sizeBytes: 7
        )

        let resolved = try await poolManager.resolveModelPath(modelId: modelId)
        #expect(resolved.standardizedFileURL.path == modelFileURL.standardizedFileURL.path)

        // Missing file on disk
        let missingModelId = "mlx-community/missing"
        try await poolManager.registerModel(
            id: missingModelId,
            storagePoolId: volume.id,
            relativePath: "not_found.safetensors",
            sizeBytes: 10
        )
        await #expect(throws: StorageError.self) {
            _ = try await poolManager.resolveModelPath(modelId: missingModelId)
        }

        // Unregistered model
        await #expect(throws: StorageError.self) {
            _ = try await poolManager.resolveModelPath(modelId: "unregistered")
        }

        await dbManager.shutdown()
    }

    @Test func pathTraversalAndModelDeletion() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let volumeRepo = VolumeRepository(databaseManager: dbManager)
        let poolManager = StoragePoolManager(volumeRepository: volumeRepo)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_test_sec_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let volume = try await poolManager.registerPool(path: tempDir, alias: "SecPool", isDefault: true)
        #expect(!volume.fileSystem.isEmpty)

        // Adversarial paths must be rejected
        for badPath in ["", "../escape", "models/../../escape", "/etc/passwd", "a\\b", "./hidden", "bad\0name"] {
            #expect(throws: MLXStationError.self) {
                _ = try StoragePoolManager.validateSafeRelativePath(badPath, within: tempDir)
            }
        }
        for badModelId in ["", "../evil", "org/model/extra", "org/..", ".", "org\\model"] {
            #expect(throws: MLXStationError.self) {
                try StoragePoolManager.validateSafeModelId(badModelId)
            }
        }
        try StoragePoolManager.validateSafeModelId("mlx-community/Qwen2.5-7B-Instruct-4bit")

        // Delete must remove both directory on disk and DB record
        let modelDir = tempDir.appendingPathComponent("models/mlx-community/test-del", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        let weightsURL = modelDir.appendingPathComponent("model.safetensors")
        try Data("weights".utf8).write(to: weightsURL)

        try await poolManager.registerModel(
            id: "mlx-community/test-del",
            storagePoolId: volume.id,
            relativePath: "models/mlx-community/test-del",
            sizeBytes: 7
        )
        #expect(FileManager.default.fileExists(atPath: modelDir.path) == true)

        try await poolManager.deleteModel(id: "mlx-community/test-del")
        #expect(FileManager.default.fileExists(atPath: modelDir.path) == false)
        let fetched = try await volumeRepo.getModel(id: "mlx-community/test-del")
        #expect(fetched == nil)

        // Usage by model aggregation
        let reqRepo = RequestLogRepository(databaseManager: dbManager)
        try await reqRepo.logRequest(
            modelId: "model-a",
            clientApp: "cli",
            promptTokens: 100,
            completionTokens: 50,
            ttftMs: 20,
            generationTps: 40.0,
            totalDurationMs: 1200,
            peakMemoryBytes: 1_000_000,
            engineType: "native_swift"
        )
        try await reqRepo.logRequest(
            modelId: "model-a",
            clientApp: "cli",
            promptTokens: 100,
            completionTokens: 50,
            ttftMs: 15,
            generationTps: 60.0,
            totalDurationMs: 900,
            peakMemoryBytes: 1_000_000,
            engineType: "native_swift"
        )
        let modelStats = try await reqRepo.usageByModel()
        #expect(modelStats.count == 1)
        #expect(modelStats[0].modelId == "model-a")
        #expect(modelStats[0].requestCount == 2)
        #expect(modelStats[0].averageTPS == 50.0)
        #expect(modelStats[0].maxTPS == 60.0)

        await dbManager.shutdown()
    }
}
