import Foundation
import GRDB

public struct ChatSessionRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Identifiable, Sendable, Equatable {
    public static let databaseTableName = "chat_sessions"

    public let id: String
    public var title: String
    public var modelId: String
    public var temperature: Double
    public var topP: Double
    public var maxTokens: Int
    public let createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case modelId = "model_id"
        case temperature
        case topP = "top_p"
        case maxTokens = "max_tokens"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        title: String,
        modelId: String,
        temperature: Double = 0.7,
        topP: Double = 0.9,
        maxTokens: Int = 2048,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.modelId = modelId
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ChatMessageRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Identifiable, Sendable, Equatable {
    public static let databaseTableName = "chat_messages"

    public let id: String
    public let sessionId: String
    public let role: String
    public var content: String
    public let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case sessionId = "session_id"
        case role
        case content
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString,
        sessionId: String,
        role: String,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionId = sessionId
        self.role = role
        self.content = content
        self.createdAt = createdAt
    }
}

public actor ChatHistoryRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func getAllSessions() async throws -> [ChatSessionRecord] {
        try await databaseManager.read { db in
            try ChatSessionRecord
                .order(Column("updated_at").desc)
                .fetchAll(db)
        }
    }

    public func getSession(id: String) async throws -> ChatSessionRecord? {
        try await databaseManager.read { db in
            try ChatSessionRecord
                .filter(Column("id") == id)
                .fetchOne(db)
        }
    }

    public func saveSession(_ session: ChatSessionRecord) async throws {
        try await databaseManager.write { db in
            try session.save(db)
        }
    }

    public func deleteSession(id: String) async throws {
        try await databaseManager.write { db in
            _ = try ChatSessionRecord
                .filter(Column("id") == id)
                .deleteAll(db)
        }
    }

    public func getMessages(forSessionId sessionId: String) async throws -> [ChatMessageRecord] {
        try await databaseManager.read { db in
            try ChatMessageRecord
                .filter(Column("session_id") == sessionId)
                .order(Column("created_at").asc)
                .fetchAll(db)
        }
    }

    public func saveMessage(_ message: ChatMessageRecord) async throws {
        try await databaseManager.write { db in
            try message.save(db)
            try db.execute(
                sql: "UPDATE chat_sessions SET updated_at = ? WHERE id = ?",
                arguments: [Date(), message.sessionId]
            )
        }
    }

    public func saveMessages(_ messages: [ChatMessageRecord], sessionId: String) async throws {
        try await databaseManager.write { db in
            for msg in messages {
                try msg.save(db)
            }
            try db.execute(
                sql: "UPDATE chat_sessions SET updated_at = ? WHERE id = ?",
                arguments: [Date(), sessionId]
            )
        }
    }

    public func updateMessageContent(id: String, content: String) async throws {
        try await databaseManager.write { db in
            try db.execute(
                sql: "UPDATE chat_messages SET content = ? WHERE id = ?",
                arguments: [content, id]
            )
        }
    }

    public func clearMessages(forSessionId sessionId: String) async throws {
        try await databaseManager.write { db in
            _ = try ChatMessageRecord
                .filter(Column("session_id") == sessionId)
                .deleteAll(db)
        }
    }

    public func updateSessionTitle(id: String, title: String) async throws {
        try await databaseManager.write { db in
            try db.execute(
                sql: "UPDATE chat_sessions SET title = ?, updated_at = ? WHERE id = ?",
                arguments: [title, Date(), id]
            )
        }
    }

    public func updateSessionModel(id: String, modelId: String) async throws {
        try await databaseManager.write { db in
            try db.execute(
                sql: "UPDATE chat_sessions SET model_id = ?, updated_at = ? WHERE id = ?",
                arguments: [modelId, Date(), id]
            )
        }
    }

    public func updateSessionParameters(id: String, temperature: Double, topP: Double, maxTokens: Int) async throws {
        try await databaseManager.write { db in
            try db.execute(
                sql: "UPDATE chat_sessions SET temperature = ?, top_p = ?, max_tokens = ?, updated_at = ? WHERE id = ?",
                arguments: [temperature, topP, maxTokens, Date(), id]
            )
        }
    }

    @discardableResult
    public func pruneOlderThan(days: Int) async throws -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        return try await databaseManager.write { db in
            try ChatSessionRecord
                .filter(Column("updated_at") < cutoff)
                .deleteAll(db)
        }
    }

    public func deleteMessagesAfter(sessionId: String, messageId: String, inclusive: Bool) async throws {
        try await databaseManager.write { db in
            guard let target = try ChatMessageRecord
                .filter(Column("session_id") == sessionId && Column("id") == messageId)
                .fetchOne(db) else {
                return
            }
            if inclusive {
                _ = try ChatMessageRecord
                    .filter(Column("session_id") == sessionId && Column("created_at") >= target.createdAt)
                    .deleteAll(db)
            } else {
                _ = try ChatMessageRecord
                    .filter(Column("session_id") == sessionId && Column("created_at") > target.createdAt)
                    .deleteAll(db)
            }
        }
    }
}

