import Foundation
import GRDB

public actor DatabaseManager {
    public let dbWriter: any DatabaseWriter
    public let databaseURL: URL?

    public static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mlx-station", isDirectory: true)
    }

    public static var defaultDatabaseURL: URL {
        defaultDirectoryURL.appendingPathComponent("mlx_telemetry.sqlite")
    }

    public init(databaseURL: URL? = nil, inMemory: Bool = false) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.qos = .userInitiated

        if inMemory {
            self.databaseURL = nil
            let queue = try DatabaseQueue(configuration: configuration)
            self.dbWriter = queue
        } else {
            let targetURL = databaseURL ?? Self.defaultDatabaseURL
            let directory = targetURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            configuration.prepareDatabase { db in
                try db.execute(sql: "PRAGMA journal_mode = WAL;")
                try db.execute(sql: "PRAGMA synchronous = NORMAL;")
                try db.execute(sql: "PRAGMA foreign_keys = ON;")
            }

            self.databaseURL = targetURL
            let pool = try DatabasePool(path: targetURL.path, configuration: configuration)
            self.dbWriter = pool
        }

        try DatabaseMigrations.migrator.migrate(self.dbWriter)
    }

    public func read<T: Sendable>(_ block: @Sendable @escaping (Database) throws -> T) throws -> T {
        try dbWriter.read(block)
    }

    public func write<T: Sendable>(_ block: @Sendable @escaping (Database) throws -> T) throws -> T {
        try dbWriter.write(block)
    }

    public func shutdown() {
        // Releases resources; pool / queue flush WAL and connections
    }
}
