import Foundation
import Testing
import GRDB
@testable import MLXCore

@Suite("Chat History Repository Tests")
struct ChatHistoryRepositoryTests {

    @Test func chatSessionAndMessageCRUD() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let repo = ChatHistoryRepository(databaseManager: dbManager)

        // 1. Initial list should be empty
        let initialSessions = try await repo.getAllSessions()
        #expect(initialSessions.isEmpty)

        // 2. Create session
        let session = ChatSessionRecord(
            title: "Test Discussion",
            modelId: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
            temperature: 0.8,
            topP: 0.95,
            maxTokens: 4096
        )
        try await repo.saveSession(session)

        let fetched = try await repo.getSession(id: session.id)
        #expect(fetched != nil)
        #expect(fetched?.title == "Test Discussion")
        #expect(fetched?.temperature == 0.8)
        #expect(fetched?.topP == 0.95)
        #expect(fetched?.maxTokens == 4096)

        // 3. Add messages
        let userMsg = ChatMessageRecord(
            sessionId: session.id,
            role: "user",
            content: "Hello, write a swift function"
        )
        try await repo.saveMessage(userMsg)

        let assistantMsg = ChatMessageRecord(
            sessionId: session.id,
            role: "assistant",
            content: "Here is your function: func hello() {}"
        )
        try await repo.saveMessage(assistantMsg)

        let messages = try await repo.getMessages(forSessionId: session.id)
        #expect(messages.count == 2)
        #expect(messages[0].role == "user")
        #expect(messages[1].role == "assistant")

        // 4. Update title and parameters
        try await repo.updateSessionTitle(id: session.id, title: "Renamed Session")
        try await repo.updateSessionParameters(id: session.id, temperature: 0.5, topP: 0.85, maxTokens: 2048)

        let updated = try await repo.getSession(id: session.id)
        #expect(updated?.title == "Renamed Session")
        #expect(updated?.temperature == 0.5)
        #expect(updated?.topP == 0.85)
        #expect(updated?.maxTokens == 2048)

        // 5. Delete session (cascade deletes messages)
        try await repo.deleteSession(id: session.id)
        let afterDelete = try await repo.getSession(id: session.id)
        #expect(afterDelete == nil)

        let orphanedMessages = try await repo.getMessages(forSessionId: session.id)
        #expect(orphanedMessages.isEmpty)
    }

    @Test func clearMessagesKeepsSession() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let repo = ChatHistoryRepository(databaseManager: dbManager)

        let session = ChatSessionRecord(title: "Session to clear", modelId: "test-model")
        try await repo.saveSession(session)

        let msg1 = ChatMessageRecord(sessionId: session.id, role: "user", content: "Msg 1")
        let msg2 = ChatMessageRecord(sessionId: session.id, role: "assistant", content: "Msg 2")
        try await repo.saveMessage(msg1)
        try await repo.saveMessage(msg2)

        var messages = try await repo.getMessages(forSessionId: session.id)
        #expect(messages.count == 2)

        try await repo.clearMessages(forSessionId: session.id)
        messages = try await repo.getMessages(forSessionId: session.id)
        #expect(messages.isEmpty)

        let stillExists = try await repo.getSession(id: session.id)
        #expect(stillExists != nil)
    }
}
