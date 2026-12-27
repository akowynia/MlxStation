import Foundation
import GRDB

public actor ModelProfileRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func getProfile(forModelId modelId: String) async throws -> ModelProfileRecord? {
        try await databaseManager.read { db in
            try ModelProfileRecord.fetchOne(db, key: modelId)
        }
    }

    public func getAllProfiles() async throws -> [ModelProfileRecord] {
        try await databaseManager.read { db in
            try ModelProfileRecord.order(Column("updated_at").desc).fetchAll(db)
        }
    }

    public func saveProfile(_ profile: ModelProfileRecord) async throws {
        let sanitized = profile.sanitized()
        try await databaseManager.write { db in
            try sanitized.save(db)
        }
    }

    public func deleteProfile(forModelId modelId: String) async throws {
        try await databaseManager.write { db in
            _ = try ModelProfileRecord.deleteOne(db, key: modelId)
        }
    }
}
