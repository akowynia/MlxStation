import Foundation
import GRDB

public actor BenchmarkRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func saveRun(_ run: BenchmarkRunRecord) async throws {
        try await databaseManager.write { db in
            try run.save(db)
        }
    }

    public func saveResult(_ result: BenchmarkResultRecord) async throws {
        try await databaseManager.write { db in
            try result.save(db)
        }
    }

    public func fetchRuns(limit: Int = 50) async throws -> [BenchmarkRunRecord] {
        try await databaseManager.read { db in
            try BenchmarkRunRecord
                .order(Column("created_at").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    public func fetchResults(forRunId runId: String) async throws -> [BenchmarkResultRecord] {
        try await databaseManager.read { db in
            try BenchmarkResultRecord
                .filter(Column("run_id") == runId)
                .order(Column("generation_tps").desc)
                .fetchAll(db)
        }
    }

    public func fetchAllResults(modelId: String? = nil, limit: Int = 200) async throws -> [BenchmarkResultRecord] {
        try await databaseManager.read { db in
            var query = BenchmarkResultRecord.order(Column("created_at").desc)
            if let modelId, !modelId.isEmpty {
                query = query.filter(Column("model_id") == modelId)
            }
            return try query.limit(limit).fetchAll(db)
        }
    }

    public func deleteRun(id: String) async throws {
        try await databaseManager.write { db in
            _ = try BenchmarkRunRecord.deleteOne(db, key: id)
        }
    }

    public func deleteResult(id: String) async throws {
        try await databaseManager.write { db in
            _ = try BenchmarkResultRecord.deleteOne(db, key: id)
        }
    }

    public func clearAll() async throws {
        try await databaseManager.write { db in
            try db.execute(sql: "DELETE FROM benchmark_results")
            try db.execute(sql: "DELETE FROM benchmark_runs")
        }
    }

    public func latestMeasuredTPS(forModelId modelId: String) async throws -> Double? {
        try await databaseManager.read { db in
            try Double.fetchOne(
                db,
                sql: """
                SELECT generation_tps FROM benchmark_results
                WHERE model_id = ? AND status = 'completed' AND generation_tps > 0
                ORDER BY created_at DESC LIMIT 1
                """,
                arguments: [modelId]
            )
        }
    }

    public func calibrationFactor() async throws -> Double {
        try await databaseManager.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT generation_tps, llmfit_estimated_tps
                FROM benchmark_results
                WHERE status = 'completed'
                  AND generation_tps > 0
                  AND llmfit_estimated_tps IS NOT NULL
                  AND llmfit_estimated_tps > 0
                ORDER BY created_at DESC
                LIMIT 20
                """
            )
            guard !rows.isEmpty else { return 1.0 }
            var ratios: [Double] = []
            for row in rows {
                let measured: Double = row["generation_tps"] ?? 0
                let est: Double = row["llmfit_estimated_tps"] ?? 0
                if measured > 0 && est > 0 {
                    ratios.append(measured / est)
                }
            }
            guard !ratios.isEmpty else { return 1.0 }
            let sorted = ratios.sorted()
            let median = sorted[sorted.count / 2]
            return min(max(median, 0.5), 2.0)
        }
    }
}
