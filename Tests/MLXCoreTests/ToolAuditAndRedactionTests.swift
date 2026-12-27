import Foundation
import Testing
@testable import MLXCore

@Suite("SecretRedactor & ToolCallAuditRepository Tests")
struct ToolAuditAndRedactionTests {

    @Test func secretRedactorMasksBearerAPIKeysAndJSONCredentials() {
        let raw = """
        {"authorization":"Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig","api_key":"sk-proj-1234567890abcdef","hf":"hf_AbCdEfGh123456","gh":"ghp_SecretToken99999","sess":"mlxs_sess_abcdef123456","aws":"AKIA1234567890ABCDEF","password":"MyPassword!123","safe":"hello"}
        """
        let redacted = SecretRedactor.redact(raw)
        #expect(!redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!redacted.contains("sk-proj-1234567890abcdef"))
        #expect(!redacted.contains("hf_AbCdEfGh123456"))
        #expect(!redacted.contains("ghp_SecretToken99999"))
        #expect(!redacted.contains("mlxs_sess_abcdef123456"))
        #expect(!redacted.contains("AKIA1234567890ABCDEF"))
        #expect(!redacted.contains("MyPassword!123"))
        #expect(redacted.contains("***REDACTED***"))
        #expect(redacted.contains("hello"))
    }

    @Test func toolCallAuditRepositoryRedactsBeforePersistenceAndPrunes() async throws {
        let db = try DatabaseManager(inMemory: true)
        let repo = ToolCallAuditRepository(databaseManager: db)

        try await repo.record(
            clientApp: "local-api",
            modelId: "qwen-test",
            protocolType: "anthropic",
            toolName: "http_request",
            arguments: #"{"url":"https://api.example.com","token":"sk-secret123456789"}"#,
            wasRepaired: true,
            durationMs: 42.5
        )

        let records = try await repo.fetchRecent(limit: 10, clientApp: "local-api")
        #expect(records.count == 1)
        let rec = try #require(records.first)
        #expect(rec.toolName == "http_request")
        #expect(rec.wasRepaired == true)
        #expect(!rec.argumentsRedacted.contains("sk-secret123456789"))
        #expect(rec.argumentsRedacted.contains("***REDACTED***"))

        try await repo.clearAll()
        let empty = try await repo.fetchRecent()
        #expect(empty.isEmpty)
    }
}
