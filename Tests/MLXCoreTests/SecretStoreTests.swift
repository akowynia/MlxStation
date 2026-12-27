import Foundation
import Testing
@testable import MLXCore

@Suite("SecretStore & Retention Tests")
struct SecretStoreTests {

    @Test func secretStoreFileFallbackPermissionsAndCRUD() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_secret_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SecretStore(baseDirectoryURL: tempDir, useKeychain: false, inMemory: false)
        try await store.set("hf_test_secret_token_123", for: .huggingFaceToken)
        try await store.set("mlxs_adm_abc123", for: .apiAdminKey)

        let fetchedHF = try await store.get(.huggingFaceToken)
        let fetchedAdmin = try await store.get(.apiAdminKey)
        #expect(fetchedHF == "hf_test_secret_token_123")
        #expect(fetchedAdmin == "mlxs_adm_abc123")

        let filePath = tempDir.appendingPathComponent("secrets.json").path
        let attrs = try FileManager.default.attributesOfItem(atPath: filePath)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((posix & 0o777) == 0o600)

        try await store.delete(.huggingFaceToken)
        let afterDelete = try await store.get(.huggingFaceToken)
        #expect(afterDelete == nil)
    }

    @Test func timingSafeEqualsAndTokenGeneration() {
        #expect(SecretStore.timingSafeEquals("mlxs_adm_12345", "mlxs_adm_12345") == true)
        #expect(SecretStore.timingSafeEquals("mlxs_adm_12345", "mlxs_adm_12346") == false)
        #expect(SecretStore.timingSafeEquals("short", "longer_string") == false)
        #expect(SecretStore.timingSafeEquals("", "") == true)

        let t1 = SecretStore.generateSecureToken(prefix: "mlxs_adm_")
        let t2 = SecretStore.generateSecureToken(prefix: "mlxs_adm_")
        #expect(t1.hasPrefix("mlxs_adm_"))
        #expect(t1.count > 20)
        #expect(t1 != t2)
    }

    @Test func chatAndTelemetryRetentionPruning() async throws {
        let db = try DatabaseManager(inMemory: true)
        let chatRepo = ChatHistoryRepository(databaseManager: db)
        let reqRepo = RequestLogRepository(databaseManager: db)

        let oldDate = Date().addingTimeInterval(-40 * 86400)
        let recentDate = Date()

        let oldSession = ChatSessionRecord(
            title: "Old Chat",
            modelId: "m1",
            createdAt: oldDate,
            updatedAt: oldDate
        )
        let newSession = ChatSessionRecord(
            title: "Recent Chat",
            modelId: "m1",
            createdAt: recentDate,
            updatedAt: recentDate
        )
        try await chatRepo.saveSession(oldSession)
        try await chatRepo.saveSession(newSession)

        let prunedChats = try await chatRepo.pruneOlderThan(days: 30)
        #expect(prunedChats == 1)
        let remainingChats = try await chatRepo.getAllSessions()
        #expect(remainingChats.count == 1)
        #expect(remainingChats[0].title == "Recent Chat")

        try await reqRepo.insert(RequestTelemetryRecord(
            timestamp: oldDate,
            modelId: "m1",
            clientApp: "cli",
            promptTokens: 10,
            completionTokens: 10,
            ttftMs: 10,
            generationTps: 20,
            totalDurationMs: 500,
            peakMemoryBytes: 0,
            engineType: "native_swift"
        ))
        try await reqRepo.insert(RequestTelemetryRecord(
            timestamp: recentDate,
            modelId: "m1",
            clientApp: "cli",
            promptTokens: 10,
            completionTokens: 10,
            ttftMs: 10,
            generationTps: 20,
            totalDurationMs: 500,
            peakMemoryBytes: 0,
            engineType: "native_swift"
        ))

        let prunedLogs = try await reqRepo.pruneOlderThan(days: 30)
        #expect(prunedLogs == 1)
        let remainingLogs = try await reqRepo.fetchRecent(limit: 10)
        #expect(remainingLogs.count == 1)

        await db.shutdown()
    }
}
