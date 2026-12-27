import Foundation

public struct StorageVolume: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let path: URL
    public let alias: String
    public let isDefault: Bool
    public let totalSpaceBytes: Int64
    public let freeSpaceBytes: Int64
    public let fileSystem: String
    public let isAvailable: Bool

    public init(
        id: UUID,
        path: URL,
        alias: String,
        isDefault: Bool,
        totalSpaceBytes: Int64,
        freeSpaceBytes: Int64,
        fileSystem: String = "APFS",
        isAvailable: Bool
    ) {
        self.id = id
        self.path = path
        self.alias = alias
        self.isDefault = isDefault
        self.totalSpaceBytes = totalSpaceBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.fileSystem = fileSystem
        self.isAvailable = isAvailable
    }
}

