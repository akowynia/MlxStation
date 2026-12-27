import Foundation
import GRDB

public struct ToolCallAuditRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Identifiable, Sendable, Equatable {
    public static let databaseTableName = "tool_call_audit"

    public let id: String
    public let timestamp: Date
    public let clientApp: String
    public let modelId: String
    public let protocolType: String
    public let toolName: String
    public let argumentsRedacted: String
    public let wasRepaired: Bool
    public let status: String
    public let durationMs: Double

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case clientApp = "client_app"
        case modelId = "model_id"
        case protocolType = "protocol_type"
        case toolName = "tool_name"
        case argumentsRedacted = "arguments_redacted"
        case wasRepaired = "was_repaired"
        case status
        case durationMs = "duration_ms"
    }

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        clientApp: String,
        modelId: String,
        protocolType: String,
        toolName: String,
        argumentsRedacted: String,
        wasRepaired: Bool = false,
        status: String = "emitted",
        durationMs: Double = 0.0
    ) {
        self.id = id
        self.timestamp = timestamp
        self.clientApp = clientApp
        self.modelId = modelId
        self.protocolType = protocolType
        self.toolName = toolName
        self.argumentsRedacted = argumentsRedacted
        self.wasRepaired = wasRepaired
        self.status = status
        self.durationMs = durationMs
    }
}

public actor ToolCallAuditRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func record(
        clientApp: String,
        modelId: String,
        protocolType: String,
        toolName: String,
        arguments: String,
        wasRepaired: Bool = false,
        status: String = "emitted",
        durationMs: Double = 0.0
    ) async throws {
        let entry = ToolCallAuditRecord(
            clientApp: clientApp,
            modelId: modelId,
            protocolType: protocolType,
            toolName: toolName,
            argumentsRedacted: SecretRedactor.redact(arguments),
            wasRepaired: wasRepaired,
            status: status,
            durationMs: durationMs
        )
        try await databaseManager.write { db in
            try entry.insert(db)
        }
    }

    public func fetchRecent(limit: Int = 100, clientApp: String? = nil) async throws -> [ToolCallAuditRecord] {
        let boundedLimit = max(1, min(limit, 500))
        return try await databaseManager.read { db in
            var query = ToolCallAuditRecord.order(Column("timestamp").desc)
            if let app = clientApp?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
                query = query.filter(Column("client_app") == app)
            }
            return try query.limit(boundedLimit).fetchAll(db)
        }
    }

    @discardableResult
    public func pruneOlderThan(days: Int) async throws -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        return try await databaseManager.write { db in
            try ToolCallAuditRecord
                .filter(Column("timestamp") < cutoff)
                .deleteAll(db)
        }
    }

    public func clearAll() async throws {
        try await databaseManager.write { db in
            _ = try ToolCallAuditRecord.deleteAll(db)
        }
    }
}
