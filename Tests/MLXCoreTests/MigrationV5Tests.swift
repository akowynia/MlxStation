import Foundation
import Testing
import GRDB
@testable import MLXCore

@Suite("Migration v5 & LoRA Profile Tests")
struct MigrationV5Tests {

    @Test func v5MigrationAddsAdapterPathAndToolCallAuditTable() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let repo = ModelProfileRepository(databaseManager: dbManager)

        let profile = ModelProfileRecord(
            modelId: "mlx-community/test-lora-model",
            preferredEngine: .pythonMLX,
            adapterPath: "/tmp/valid_lora_adapter"
        )
        try await repo.saveProfile(profile)

        let fetched = try await repo.getProfile(forModelId: "mlx-community/test-lora-model")
        #expect(fetched?.adapterPath == "/tmp/valid_lora_adapter")

        let hasAuditTable = try await dbManager.read { db in
            try db.tableExists("tool_call_audit")
        }
        #expect(hasAuditTable == true)
    }

    @Test func modelProfileSanitizedRejectsTraversalAndNullBytesInAdapterPath() {
        let traversal = ModelProfileRecord(
            modelId: "test/model",
            adapterPath: "/tmp/models/../../etc/passwd"
        )
        #expect(traversal.sanitized().adapterPath == nil)

        let nullByte = ModelProfileRecord(
            modelId: "test/model",
            adapterPath: "/tmp/adapter\0evil"
        )
        #expect(nullByte.sanitized().adapterPath == nil)

        let empty = ModelProfileRecord(
            modelId: "test/model",
            adapterPath: "   "
        )
        #expect(empty.sanitized().adapterPath == nil)
    }
}
