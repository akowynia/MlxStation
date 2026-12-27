import Foundation
import GRDB

public struct TokenDistribution: Sendable, Equatable {
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let totalTokens: Int
    public let requestCount: Int

    public init(totalPromptTokens: Int, totalCompletionTokens: Int, totalTokens: Int, requestCount: Int) {
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.totalTokens = totalTokens
        self.requestCount = requestCount
    }
}

public struct ClientAppUsage: Sendable, Equatable {
    public let clientApp: String
    public let requestCount: Int
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let averageTPS: Double

    public init(clientApp: String, requestCount: Int, totalPromptTokens: Int, totalCompletionTokens: Int, averageTPS: Double) {
        self.clientApp = clientApp
        self.requestCount = requestCount
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.averageTPS = averageTPS
    }
}

public struct ModelUsageSummary: Sendable, Equatable {
    public let modelId: String
    public let requestCount: Int
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let averageTPS: Double
    public let maxTPS: Double

    public init(
        modelId: String,
        requestCount: Int,
        totalPromptTokens: Int = 0,
        totalCompletionTokens: Int = 0,
        averageTPS: Double,
        maxTPS: Double
    ) {
        self.modelId = modelId
        self.requestCount = requestCount
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.averageTPS = averageTPS
        self.maxTPS = maxTPS
    }

    public var totalTokens: Int {
        totalPromptTokens + totalCompletionTokens
    }
}

public actor RequestLogRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func insert(_ record: RequestTelemetryRecord) async throws {
        try await databaseManager.write { db in
            try record.insert(db)
        }
    }

    public func logRequest(
        modelId: String,
        clientApp: String,
        promptTokens: Int,
        completionTokens: Int,
        ttftMs: Double,
        generationTps: Double,
        totalDurationMs: Double,
        peakMemoryBytes: Int64 = 0,
        engineType: String
    ) async throws {
        let record = RequestTelemetryRecord(
            modelId: modelId,
            clientApp: clientApp,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            ttftMs: ttftMs,
            generationTps: generationTps,
            totalDurationMs: totalDurationMs,
            peakMemoryBytes: peakMemoryBytes,
            engineType: engineType
        )
        try await insert(record)
    }

    public func averageTPS(forModel modelId: String? = nil, since: Date? = nil) async throws -> Double {
        try await databaseManager.read { db in
            var sql = "SELECT AVG(generation_tps) FROM request_telemetry WHERE 1=1"
            var arguments: [(any DatabaseValueConvertible)?] = []

            if let modelId = modelId {
                sql += " AND model_id = ?"
                arguments.append(modelId)
            }
            if let since = since {
                sql += " AND timestamp >= ?"
                arguments.append(since)
            }

            let avg = try Double.fetchOne(db, sql: sql, arguments: StatementArguments(arguments))
            return avg ?? 0.0
        }
    }

    public func tokenDistribution(since: Date? = nil, until: Date? = nil) async throws -> TokenDistribution {
        try await databaseManager.read { db in
            var sql = """
            SELECT
                COALESCE(SUM(prompt_tokens), 0) AS sum_prompt,
                COALESCE(SUM(completion_tokens), 0) AS sum_completion,
                COUNT(*) AS req_count
            FROM request_telemetry
            WHERE 1=1
            """
            var arguments: [(any DatabaseValueConvertible)?] = []

            if let since = since {
                sql += " AND timestamp >= ?"
                arguments.append(since)
            }
            if let until = until {
                sql += " AND timestamp <= ?"
                arguments.append(until)
            }

            if let row = try Row.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) {
                let prompt: Int = row["sum_prompt"] ?? 0
                let completion: Int = row["sum_completion"] ?? 0
                let count: Int = row["req_count"] ?? 0
                return TokenDistribution(
                    totalPromptTokens: prompt,
                    totalCompletionTokens: completion,
                    totalTokens: prompt + completion,
                    requestCount: count
                )
            } else {
                return TokenDistribution(totalPromptTokens: 0, totalCompletionTokens: 0, totalTokens: 0, requestCount: 0)
            }
        }
    }

    public func usageByClientApp(since: Date? = nil) async throws -> [ClientAppUsage] {
        try await databaseManager.read { db in
            var sql = """
            SELECT client_app, COUNT(*) as req_count,
                   COALESCE(SUM(prompt_tokens), 0) as sum_prompt,
                   COALESCE(SUM(completion_tokens), 0) as sum_completion,
                   COALESCE(AVG(generation_tps), 0.0) as avg_tps
            FROM request_telemetry
            WHERE 1=1
            """
            var arguments: [(any DatabaseValueConvertible)?] = []
            if let since = since {
                sql += " AND timestamp >= ?"
                arguments.append(since)
            }
            sql += " GROUP BY client_app ORDER BY req_count DESC"

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return rows.map { row in
                ClientAppUsage(
                    clientApp: row["client_app"],
                    requestCount: row["req_count"] ?? 0,
                    totalPromptTokens: row["sum_prompt"] ?? 0,
                    totalCompletionTokens: row["sum_completion"] ?? 0,
                    averageTPS: row["avg_tps"] ?? 0.0
                )
            }
        }
    }

    public func usageByModel(since: Date? = nil) async throws -> [ModelUsageSummary] {
        try await databaseManager.read { db in
            var sql = """
            SELECT model_id, COUNT(*) as req_count,
                   COALESCE(SUM(prompt_tokens), 0) as sum_prompt,
                   COALESCE(SUM(completion_tokens), 0) as sum_completion,
                   COALESCE(AVG(generation_tps), 0.0) as avg_tps,
                   COALESCE(MAX(generation_tps), 0.0) as max_tps
            FROM request_telemetry
            WHERE 1=1
            """
            var arguments: [(any DatabaseValueConvertible)?] = []
            if let since = since {
                sql += " AND timestamp >= ?"
                arguments.append(since)
            }
            sql += " GROUP BY model_id ORDER BY req_count DESC"

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return rows.map { row in
                ModelUsageSummary(
                    modelId: row["model_id"],
                    requestCount: row["req_count"] ?? 0,
                    totalPromptTokens: row["sum_prompt"] ?? 0,
                    totalCompletionTokens: row["sum_completion"] ?? 0,
                    averageTPS: row["avg_tps"] ?? 0.0,
                    maxTPS: row["max_tps"] ?? 0.0
                )
            }
        }
    }

    @discardableResult
    public func pruneOlderThan(days: Int) async throws -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        return try await databaseManager.write { db in
            try RequestTelemetryRecord
                .filter(Column("timestamp") < cutoff)
                .deleteAll(db)
        }
    }

    public func fetchRecent(limit: Int = 100) async throws -> [RequestTelemetryRecord] {
        try await databaseManager.read { db in
            try RequestTelemetryRecord
                .order(Column("timestamp").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }
}
