import Foundation

public actor StoragePoolManager {
    public static let safetyBufferBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB

    private let volumeRepository: VolumeRepository
    private let fileManager: FileManager

    public init(volumeRepository: VolumeRepository, fileManager: FileManager = .default) {
        self.volumeRepository = volumeRepository
        self.fileManager = fileManager
    }

    /// Validates that a relative path stays strictly inside `baseURL` without traversal or symlinks escaping the boundary.
    public static func validateSafeRelativePath(_ relativePath: String, within baseURL: URL) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\\"),
              !trimmed.hasPrefix("/") else {
            throw MLXStationError.permissionDenied("Invalid path escaping storage boundary")
        }

        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw MLXStationError.permissionDenied("Invalid path escaping storage boundary")
        }

        let baseStandardized = baseURL.standardizedFileURL
        let baseResolved = baseStandardized.resolvingSymlinksInPath()
        let candidate = baseStandardized.appendingPathComponent(trimmed).standardizedFileURL
        let basePrefix = baseStandardized.path.hasSuffix("/") ? baseStandardized.path : baseStandardized.path + "/"

        guard candidate.path.hasPrefix(basePrefix) else {
            throw MLXStationError.permissionDenied("Invalid path escaping storage boundary")
        }

        let candidateResolved = candidate.resolvingSymlinksInPath()
        let resolvedPrefix = baseResolved.path.hasSuffix("/") ? baseResolved.path : baseResolved.path + "/"
        guard candidateResolved.path.hasPrefix(resolvedPrefix) else {
            throw MLXStationError.permissionDenied("Invalid path escaping storage boundary")
        }

        return candidate
    }

    /// Validates that a repository/model identifier consists of 1 or 2 safe path segments.
    public static func validateSafeModelId(_ modelId: String) throws {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\\"),
              !trimmed.hasPrefix("/"),
              !trimmed.hasSuffix("/") else {
            throw MLXStationError.permissionDenied("Invalid model identifier")
        }

        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(segments.count) else {
            throw MLXStationError.permissionDenied("Invalid model identifier")
        }

        let allowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:")
        for seg in segments {
            guard !seg.isEmpty,
                  seg != ".",
                  seg != "..",
                  seg.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) else {
                throw MLXStationError.permissionDenied("Invalid model identifier")
            }
        }
    }

    @discardableResult
    public func registerPool(
        path: URL,
        alias: String,
        isDefault: Bool = false
    ) async throws -> StorageVolume {
        let standardizedURL = path.standardizedFileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: standardizedURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw MLXStationError.directoryCreationFailed("Directory does not exist at specified path")
        }

        guard fileManager.isWritableFile(atPath: standardizedURL.path) else {
            throw MLXStationError.permissionDenied("Directory is not writable")
        }

        let existingPools = try await volumeRepository.getAllPools()
        let shouldBeDefault = isDefault || existingPools.isEmpty

        let poolRecord = StoragePoolRecord(
            id: UUID(),
            path: standardizedURL.path,
            alias: alias,
            isDefault: shouldBeDefault,
            createdAt: Date()
        )

        try await volumeRepository.insertPool(poolRecord)
        return try await buildStorageVolume(from: poolRecord)
    }

    public func listVolumes() async throws -> [StorageVolume] {
        let poolRecords = try await volumeRepository.getAllPools()
        var volumes: [StorageVolume] = []
        for pool in poolRecords {
            let volume = try await buildStorageVolume(from: pool)
            volumes.append(volume)
        }
        return volumes
    }

    public func getVolume(id: UUID) async throws -> StorageVolume? {
        guard let pool = try await volumeRepository.getPool(id: id) else {
            return nil
        }
        return try await buildStorageVolume(from: pool)
    }

    public func canFitModel(
        sizeBytes: Int64,
        targetPoolId: UUID? = nil
    ) async throws -> (canFit: Bool, targetPool: StorageVolume) {
        let volumes = try await listVolumes()
        guard !volumes.isEmpty else {
            throw MLXStationError.invalidState("No storage pools registered")
        }

        let requiredSpace = sizeBytes + Self.safetyBufferBytes

        if let targetPoolId = targetPoolId {
            guard let volume = volumes.first(where: { $0.id == targetPoolId }) else {
                throw MLXStationError.poolNotFound(id: targetPoolId)
            }
            guard volume.isAvailable else {
                throw MLXStationError.volumeUnavailable(path: volume.path.path)
            }
            let canFit = volume.freeSpaceBytes >= requiredSpace
            return (canFit: canFit, targetPool: volume)
        }

        // Check if default volume can fit
        if let defaultVolume = volumes.first(where: { $0.isDefault }),
           defaultVolume.isAvailable,
           defaultVolume.freeSpaceBytes >= requiredSpace {
            return (canFit: true, targetPool: defaultVolume)
        }

        // Find available volume with maximum free space
        let availableVolumes = volumes.filter { $0.isAvailable }
        guard let bestVolume = availableVolumes.max(by: { $0.freeSpaceBytes < $1.freeSpaceBytes }) else {
            // If none are available, return the first volume with canFit = false
            let fallback = volumes[0]
            return (canFit: false, targetPool: fallback)
        }

        let canFit = bestVolume.freeSpaceBytes >= requiredSpace
        return (canFit: canFit, targetPool: bestVolume)
    }

    public func resolveModelPath(modelId: String) async throws -> URL {
        guard let model = try await volumeRepository.getModel(id: modelId) else {
            throw StorageError.modelNotFound(id: modelId)
        }

        guard let pool = try await volumeRepository.getPool(id: model.storagePoolId) else {
            throw StorageError.poolNotFound(id: model.storagePoolId)
        }

        let poolURL = URL(fileURLWithPath: pool.path)
        guard DiskSpaceTracker.isVolumeAvailable(at: poolURL) else {
            throw StorageError.volumeUnavailable(path: pool.path)
        }

        let modelURL = try Self.validateSafeRelativePath(model.relativePath, within: poolURL)
        guard fileManager.fileExists(atPath: modelURL.path) else {
            throw StorageError.modelNotFound(id: "\(modelId) on volume")
        }

        return modelURL
    }

    public func registerModel(
        id: String,
        storagePoolId: UUID,
        relativePath: String,
        sizeBytes: Int64,
        quantization: String? = nil,
        contextLength: Int? = nil
    ) async throws {
        guard (try await volumeRepository.getPool(id: storagePoolId)) != nil else {
            throw MLXStationError.poolNotFound(id: storagePoolId)
        }

        let model = RegisteredModelRecord(
            id: id,
            storagePoolId: storagePoolId,
            relativePath: relativePath,
            sizeBytes: sizeBytes,
            quantization: quantization,
            contextLength: contextLength,
            createdAt: Date()
        )
        try await volumeRepository.insertModel(model)
    }

    public func deleteModel(id: String) async throws {
        guard let model = try await volumeRepository.getModel(id: id) else {
            throw StorageError.modelNotFound(id: id)
        }

        if let pool = try await volumeRepository.getPool(id: model.storagePoolId) {
            let poolURL = URL(fileURLWithPath: pool.path)
            guard DiskSpaceTracker.isVolumeAvailable(at: poolURL) else {
                throw StorageError.volumeUnavailable(path: pool.path)
            }
            let modelURL = try Self.validateSafeRelativePath(model.relativePath, within: poolURL)
            if fileManager.fileExists(atPath: modelURL.path) {
                try fileManager.removeItem(at: modelURL)
            }
        }

        try await volumeRepository.deleteModel(id: id)
    }

    public func moveModel(id: String, to targetPoolId: UUID) async throws {
        guard let model = try await volumeRepository.getModel(id: id) else {
            throw StorageError.modelNotFound(id: id)
        }
        guard model.storagePoolId != targetPoolId else { return }

        guard let sourcePool = try await volumeRepository.getPool(id: model.storagePoolId) else {
            throw StorageError.poolNotFound(id: model.storagePoolId)
        }
        guard let targetPool = try await volumeRepository.getPool(id: targetPoolId) else {
            throw StorageError.poolNotFound(id: targetPoolId)
        }

        let sourcePoolURL = URL(fileURLWithPath: sourcePool.path)
        let targetPoolURL = URL(fileURLWithPath: targetPool.path)
        let sourceURL = try Self.validateSafeRelativePath(model.relativePath, within: sourcePoolURL)
        let targetURL = try Self.validateSafeRelativePath(model.relativePath, within: targetPoolURL)

        let targetDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: targetDir.path) {
            try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        if fileManager.fileExists(atPath: sourceURL.path) {
            if fileManager.fileExists(atPath: targetURL.path) {
                try fileManager.removeItem(at: targetURL)
            }
            try fileManager.moveItem(at: sourceURL, to: targetURL)
        }

        var updatedModel = model
        updatedModel.storagePoolId = targetPoolId
        try await volumeRepository.insertModel(updatedModel)
    }

    public func copyModel(id: String, to targetPoolId: UUID, newId: String? = nil) async throws {
        guard let model = try await volumeRepository.getModel(id: id) else {
            throw StorageError.modelNotFound(id: id)
        }

        guard let sourcePool = try await volumeRepository.getPool(id: model.storagePoolId) else {
            throw StorageError.poolNotFound(id: model.storagePoolId)
        }
        guard let targetPool = try await volumeRepository.getPool(id: targetPoolId) else {
            throw StorageError.poolNotFound(id: targetPoolId)
        }

        let modelIdentifier = newId ?? "\(id)-copy"
        let relativePath = modelIdentifier.replacingOccurrences(of: "/", with: "--")
        let sourcePoolURL = URL(fileURLWithPath: sourcePool.path)
        let targetPoolURL = URL(fileURLWithPath: targetPool.path)
        let sourceURL = try Self.validateSafeRelativePath(model.relativePath, within: sourcePoolURL)
        let targetURL = try Self.validateSafeRelativePath(relativePath, within: targetPoolURL)

        let targetDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: targetDir.path) {
            try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        if fileManager.fileExists(atPath: sourceURL.path) {
            if fileManager.fileExists(atPath: targetURL.path) {
                try fileManager.removeItem(at: targetURL)
            }
            try fileManager.copyItem(at: sourceURL, to: targetURL)
        }

        let copiedModel = RegisteredModelRecord(
            id: modelIdentifier,
            storagePoolId: targetPoolId,
            relativePath: relativePath,
            sizeBytes: model.sizeBytes,
            quantization: model.quantization,
            contextLength: model.contextLength,
            createdAt: Date()
        )
        try await volumeRepository.insertModel(copiedModel)
    }

    private func buildStorageVolume(from record: StoragePoolRecord) async throws -> StorageVolume {
        let poolURL = URL(fileURLWithPath: record.path)
        let isAvailable = DiskSpaceTracker.isVolumeAvailable(at: poolURL)
        let space = DiskSpaceTracker.querySpace(at: poolURL)
        let fsType = isAvailable ? DiskSpaceTracker.fileSystemType(at: poolURL) : "Unknown"

        return StorageVolume(
            id: record.id,
            path: poolURL,
            alias: record.alias,
            isDefault: record.isDefault,
            totalSpaceBytes: space?.totalSpaceBytes ?? 0,
            freeSpaceBytes: space?.freeSpaceBytes ?? 0,
            fileSystem: fsType,
            isAvailable: isAvailable
        )
    }
}

