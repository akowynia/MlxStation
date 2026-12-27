import Testing
import Foundation
import MLXCore
import MLXInference
import MLXServer

@Suite("ModelResolver Tests")
struct ModelResolverTests {

    private func makeFixture() async throws -> (DatabaseManager, VolumeRepository, ModelResolver, StoragePoolRecord) {
        let db = try DatabaseManager(inMemory: true)
        let repo = VolumeRepository(databaseManager: db)
        let pool = StoragePoolRecord(
            id: UUID(),
            path: FileManager.default.temporaryDirectory.path,
            alias: "TestNVMe",
            isDefault: true
        )
        try await repo.insertPool(pool)
        try await repo.insertModel(
            RegisteredModelRecord(
                id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                storagePoolId: pool.id,
                relativePath: "qwen-coder-32b",
                sizeBytes: 18_000_000_000,
                quantization: "4bit",
                contextLength: 32768
            )
        )
        try await repo.insertModel(
            RegisteredModelRecord(
                id: "mlx-community/gemma-4-e2b-it-4bit",
                storagePoolId: pool.id,
                relativePath: "gemma-4-e2b",
                sizeBytes: 2_500_000_000,
                quantization: "4bit",
                contextLength: 8192
            )
        )
        let resolver = ModelResolver(volumeRepository: repo)
        return (db, repo, resolver, pool)
    }

    @Test("Resolves exact registered model identifier")
    func testExactMatch() async throws {
        let (db, _, resolver, _) = try await makeFixture()
        let resolved = try await resolver.resolve(modelName: "  mlx-community/Qwen2.5-Coder-32B-Instruct-4bit  ")
        #expect(resolved.targetModelId == "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit")
        #expect(resolved.contextLength == 32768)
        #expect(resolved.preferredEngine == .nativeSwift)
        await db.shutdown()
    }

    @Test("Resolves fuzzy suffix and case-insensitive match")
    func testFuzzyMatch() async throws {
        let (db, _, resolver, _) = try await makeFixture()
        let bySuffix = try await resolver.resolve(modelName: "qwen2.5-coder-32b-instruct-4bit")
        #expect(bySuffix.targetModelId == "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit")

        let bySubstring = try await resolver.resolve(modelName: "gemma-4-e2b")
        #expect(bySubstring.targetModelId == "mlx-community/gemma-4-e2b-it-4bit")
        #expect(bySubstring.contextLength == 8192)
        await db.shutdown()
    }

    @Test("Falls back directly for unknown model identifiers")
    func testDirectFallback() async throws {
        let (db, _, resolver, _) = try await makeFixture()
        let resolved = try await resolver.resolve(modelName: "mlx-community/Some-New-Model-4bit")
        #expect(resolved.targetModelId == "mlx-community/Some-New-Model-4bit")
        #expect(resolved.contextLength == nil)
        await db.shutdown()
    }
}
