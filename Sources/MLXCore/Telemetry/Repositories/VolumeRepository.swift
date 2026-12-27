import Foundation
import GRDB

public actor VolumeRepository {
    private let databaseManager: DatabaseManager

    public init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    public func insertPool(_ pool: StoragePoolRecord) async throws {
        try await databaseManager.write { db in
            if pool.isDefault {
                try db.execute(sql: "UPDATE storage_pools SET is_default = 0")
            }
            try pool.insert(db)
        }
    }

    public func updatePool(_ pool: StoragePoolRecord) async throws {
        try await databaseManager.write { db in
            if pool.isDefault {
                try db.execute(sql: "UPDATE storage_pools SET is_default = 0 WHERE id != ?", arguments: [pool.id])
            }
            try pool.update(db)
        }
    }

    public func deletePool(id: UUID) async throws {
        try await databaseManager.write { db in
            _ = try StoragePoolRecord.deleteOne(db, key: id)
        }
    }

    public func getAllPools() async throws -> [StoragePoolRecord] {
        try await databaseManager.read { db in
            try StoragePoolRecord.order(Column("created_at").asc).fetchAll(db)
        }
    }

    public func getPool(id: UUID) async throws -> StoragePoolRecord? {
        try await databaseManager.read { db in
            try StoragePoolRecord.fetchOne(db, key: id)
        }
    }

    public func getDefaultPool() async throws -> StoragePoolRecord? {
        try await databaseManager.read { db in
            try StoragePoolRecord
                .filter(Column("is_default") == true)
                .fetchOne(db)
        }
    }

    public func setDefaultPool(id: UUID) async throws {
        try await databaseManager.write { db in
            try db.execute(sql: "UPDATE storage_pools SET is_default = 0")
            try db.execute(sql: "UPDATE storage_pools SET is_default = 1 WHERE id = ?", arguments: [id])
        }
    }

    public func insertModel(_ model: RegisteredModelRecord) async throws {
        try await databaseManager.write { db in
            try model.save(db)
        }
    }

    public func getModel(id: String) async throws -> RegisteredModelRecord? {
        try await databaseManager.read { db in
            try RegisteredModelRecord.fetchOne(db, key: id)
        }
    }

    public func getAllModels() async throws -> [RegisteredModelRecord] {
        try await databaseManager.read { db in
            try RegisteredModelRecord.order(Column("created_at").desc).fetchAll(db)
        }
    }

    public func getModels(forPoolId poolId: UUID) async throws -> [RegisteredModelRecord] {
        try await databaseManager.read { db in
            try RegisteredModelRecord
                .filter(Column("storage_pool_id") == poolId)
                .fetchAll(db)
        }
    }

    public func deleteModel(id: String) async throws {
        try await databaseManager.write { db in
            _ = try RegisteredModelRecord.deleteOne(db, key: id)
        }
    }
}

