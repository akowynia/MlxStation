import Foundation
import CryptoKit
import Darwin

/// Metadata sidecar stored alongside each persisted KV cache `.safetensors` file.
public struct DiskKVCacheMetadata: Codable, Sendable, Equatable {
    public let key: String
    public let modelId: String
    public let adapterId: String?
    public let kvBits: Int?
    public let kvGroupSize: Int
    public let quantizedKVStart: Int
    public let tokenCount: Int
    public var byteSize: Int64
    public let createdAt: Date
    public var lastAccessedAt: Date
    public let layerCount: Int
    public let layerMetaStates: [[String]]
    public let engineType: String

    public init(
        key: String,
        modelId: String,
        adapterId: String? = nil,
        kvBits: Int? = nil,
        kvGroupSize: Int = 64,
        quantizedKVStart: Int = 0,
        tokenCount: Int,
        byteSize: Int64,
        createdAt: Date = Date(),
        lastAccessedAt: Date = Date(),
        layerCount: Int = 0,
        layerMetaStates: [[String]] = [],
        engineType: String = "native_swift"
    ) {
        self.key = key
        self.modelId = modelId
        self.adapterId = adapterId
        self.kvBits = kvBits
        self.kvGroupSize = kvGroupSize
        self.quantizedKVStart = quantizedKVStart
        self.tokenCount = tokenCount
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
        self.layerCount = layerCount
        self.layerMetaStates = layerMetaStates
        self.engineType = engineType
    }
}

/// Resolved on-disk KV cache entry.
public struct DiskKVCacheEntry: Sendable, Equatable {
    public let metadata: DiskKVCacheMetadata
    public let safetensorsURL: URL
    public let metadataURL: URL

    public init(metadata: DiskKVCacheMetadata, safetensorsURL: URL, metadataURL: URL) {
        self.metadata = metadata
        self.safetensorsURL = safetensorsURL
        self.metadataURL = metadataURL
    }
}

/// Manages persistent disk-backed KV caches inside the active storage pool with
/// SHA-256 deterministic keys, strict path-traversal/symlink checks, free-space guards,
/// and LRU eviction.
public actor DiskKVCacheManager {
    public static let defaultMaxSizeBytes: Int64 = 10 * 1024 * 1024 * 1024 // 10 GB
    public static let cacheSubdirectoryName = "kv_cache"

    public let maxSizeBytes: Int64
    private let storagePoolManager: StoragePoolManager?
    private let fallbackDirectoryURL: URL
    private let fileManager: FileManager

    public init(
        maxSizeBytes: Int64 = DiskKVCacheManager.defaultMaxSizeBytes,
        storagePoolManager: StoragePoolManager? = nil,
        fallbackDirectoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.maxSizeBytes = max(1024, maxSizeBytes)
        self.storagePoolManager = storagePoolManager
        self.fallbackDirectoryURL = (fallbackDirectoryURL ?? DatabaseManager.defaultDirectoryURL.appendingPathComponent(Self.cacheSubdirectoryName, isDirectory: true)).standardizedFileURL
        self.fileManager = fileManager
    }

    /// Computes a deterministic SHA-256 key covering model, adapter, KV quantization config,
    /// and prefix token IDs aligned to `blockBoundary`.
    public static func makeCacheKey(
        modelId: String,
        adapterId: String?,
        kvBits: Int?,
        kvGroupSize: Int,
        quantizedKVStart: Int,
        prefixTokens: [Int],
        blockBoundary: Int = 256
    ) -> (key: String, alignedTokenCount: Int) {
        let safeBoundary = max(1, blockBoundary)
        let alignedCount = safeBoundary > 1
            ? (prefixTokens.count / safeBoundary) * safeBoundary
            : prefixTokens.count

        guard alignedCount > 0 else {
            return ("", 0)
        }

        var hasher = SHA256()
        func feed(_ string: String) {
            hasher.update(data: Data(string.utf8))
            hasher.update(data: Data([0x00]))
        }

        feed("v1")
        feed(modelId)
        feed(adapterId ?? "")
        feed(kvBits.map(String.init) ?? "none")
        feed(String(kvGroupSize))
        feed(String(quantizedKVStart))
        feed(String(alignedCount))

        var tokenBytes = Data(capacity: alignedCount * MemoryLayout<Int64>.size)
        for idx in 0..<alignedCount {
            var le = Int64(prefixTokens[idx]).littleEndian
            withUnsafeBytes(of: &le) { raw in
                tokenBytes.append(contentsOf: raw)
            }
        }
        hasher.update(data: tokenBytes)

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, alignedCount)
    }

    /// Validates that a cache key is strictly a 64-character lowercase SHA-256 hex digest.
    public static func isValidCacheKey(_ key: String) -> Bool {
        guard key.count == 64 else { return false }
        return key.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    /// Resolves and creates the active KV cache directory inside an available storage pool,
    /// falling back to the daemon base directory when no pool is registered.
    public func resolveCacheDirectoryURL() async throws -> URL {
        if let poolManager = storagePoolManager {
            let volumes = (try? await poolManager.listVolumes()) ?? []
            let selected = volumes.first(where: { $0.isDefault && $0.isAvailable })
                ?? volumes.first(where: { $0.isAvailable })
            if let vol = selected {
                let cacheURL = try StoragePoolManager.validateSafeRelativePath(
                    Self.cacheSubdirectoryName,
                    within: vol.path
                )
                try ensureDirectoryExists(cacheURL)
                return cacheURL
            }
        }

        let parentURL = fallbackDirectoryURL.deletingLastPathComponent()
        try ensureDirectoryExists(parentURL)
        let dirName = fallbackDirectoryURL.lastPathComponent
        let validated = try StoragePoolManager.validateSafeRelativePath(dirName, within: parentURL)
        try ensureDirectoryExists(validated)
        return validated
    }

    /// Looks up a cached KV entry by key, verifies symlink safety, and touches LRU access time.
    public func lookup(key: String) async throws -> DiskKVCacheEntry? {
        guard Self.isValidCacheKey(key) else {
            throw MLXStationError.permissionDenied("Invalid KV cache key format")
        }

        let cacheDir = try await resolveCacheDirectoryURL()
        let safetensorsURL = try StoragePoolManager.validateSafeRelativePath("\(key).safetensors", within: cacheDir)
        let metadataURL = try StoragePoolManager.validateSafeRelativePath("\(key).meta.json", within: cacheDir)

        guard isRegularFile(at: safetensorsURL), isRegularFile(at: metadataURL) else {
            return nil
        }

        guard let data = try? Data(contentsOf: metadataURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var metadata = try? decoder.decode(DiskKVCacheMetadata.self, from: data),
              metadata.key == key else {
            return nil
        }

        // Update LRU access timestamp
        metadata.lastAccessedAt = Date()
        try? writeMetadata(metadata, to: metadataURL)

        return DiskKVCacheEntry(
            metadata: metadata,
            safetensorsURL: safetensorsURL,
            metadataURL: metadataURL
        )
    }

    /// Validates paths, checks storage free space safety buffer, and evicts LRU entries if needed
    /// before returning target write URLs for a new cache entry.
    public func prepareWriteTarget(
        key: String,
        estimatedBytes: Int64
    ) async throws -> (safetensorsURL: URL, metadataURL: URL) {
        guard Self.isValidCacheKey(key) else {
            throw MLXStationError.permissionDenied("Invalid KV cache key format")
        }

        let safeEstimated = max(0, estimatedBytes)
        let cacheDir = try await resolveCacheDirectoryURL()

        if let space = DiskSpaceTracker.querySpace(at: cacheDir) {
            let required = safeEstimated + StoragePoolManager.safetyBufferBytes
            if space.freeSpaceBytes < required {
                await evictIfNeeded(additionalBytes: safeEstimated)
            }
            if let refreshed = DiskSpaceTracker.querySpace(at: cacheDir),
               refreshed.freeSpaceBytes < StoragePoolManager.safetyBufferBytes {
                throw MLXStationError.insufficientDiskSpace(
                    required: required,
                    available: refreshed.freeSpaceBytes
                )
            }
        }

        await evictIfNeeded(additionalBytes: safeEstimated)

        let safetensorsURL = try StoragePoolManager.validateSafeRelativePath("\(key).safetensors", within: cacheDir)
        let metadataURL = try StoragePoolManager.validateSafeRelativePath("\(key).meta.json", within: cacheDir)
        return (safetensorsURL, metadataURL)
    }

    /// Persists entry metadata after the `.safetensors` file is written and enforces LRU capacity.
    public func commitEntry(metadata: DiskKVCacheMetadata) async throws {
        guard Self.isValidCacheKey(metadata.key) else {
            throw MLXStationError.permissionDenied("Invalid KV cache key format")
        }
        let cacheDir = try await resolveCacheDirectoryURL()
        let safetensorsURL = try StoragePoolManager.validateSafeRelativePath("\(metadata.key).safetensors", within: cacheDir)
        let metadataURL = try StoragePoolManager.validateSafeRelativePath("\(metadata.key).meta.json", within: cacheDir)

        var updated = metadata
        if let attrs = try? fileManager.attributesOfItem(atPath: safetensorsURL.path),
           let size = attrs[.size] as? Int64, size > 0 {
            updated.byteSize = size
        }

        try writeMetadata(updated, to: metadataURL)
        await evictIfNeeded(additionalBytes: 0)
    }

    /// Evicts least-recently-used cache entries until total cached size plus `additionalBytes` fits in `maxSizeBytes`.
    public func evictIfNeeded(additionalBytes: Int64) async {
        guard let cacheDir = try? await resolveCacheDirectoryURL() else { return }
        var entries = loadAllMetadata(in: cacheDir)
        var total = entries.reduce(Int64(0)) { $0 + max(0, $1.byteSize) }
        let safeAdditional = max(0, additionalBytes)

        if total + safeAdditional <= maxSizeBytes {
            return
        }

        entries.sort { $0.lastAccessedAt < $1.lastAccessedAt }
        for entry in entries {
            if total + safeAdditional <= maxSizeBytes {
                break
            }
            removeEntryFiles(key: entry.key, in: cacheDir)
            total = max(0, total - max(0, entry.byteSize))
        }
    }

    public func listEntries() async -> [DiskKVCacheMetadata] {
        guard let cacheDir = try? await resolveCacheDirectoryURL() else { return [] }
        return loadAllMetadata(in: cacheDir).sorted { $0.lastAccessedAt > $1.lastAccessedAt }
    }

    public func totalCachedBytes() async -> Int64 {
        let entries = await listEntries()
        return entries.reduce(Int64(0)) { $0 + max(0, $1.byteSize) }
    }

    public func clearAll() async {
        guard let cacheDir = try? await resolveCacheDirectoryURL() else { return }
        let entries = loadAllMetadata(in: cacheDir)
        for entry in entries {
            removeEntryFiles(key: entry.key, in: cacheDir)
        }
    }

    // MARK: - Helpers

    private func ensureDirectoryExists(_ url: URL) throws {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw MLXStationError.directoryCreationFailed("KV cache path exists and is not a directory")
            }
            return
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func isRegularFile(at url: URL) -> Bool {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeRegular
    }

    private func writeMetadata(_ metadata: DiskKVCacheMetadata, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(metadata)
        try data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    private func loadAllMetadata(in cacheDir: URL) -> [DiskKVCacheMetadata] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var results: [DiskKVCacheMetadata] = []

        for url in items where url.lastPathComponent.hasSuffix(".meta.json") {
            let key = String(url.lastPathComponent.dropLast(".meta.json".count))
            guard Self.isValidCacheKey(key),
                  let safeURL = try? StoragePoolManager.validateSafeRelativePath(url.lastPathComponent, within: cacheDir),
                  let data = try? Data(contentsOf: safeURL),
                  let meta = try? decoder.decode(DiskKVCacheMetadata.self, from: data) else {
                continue
            }
            results.append(meta)
        }

        return results
    }

    private func removeEntryFiles(key: String, in cacheDir: URL) {
        if let stURL = try? StoragePoolManager.validateSafeRelativePath("\(key).safetensors", within: cacheDir) {
            try? fileManager.removeItem(at: stURL)
        }
        if let metaURL = try? StoragePoolManager.validateSafeRelativePath("\(key).meta.json", within: cacheDir) {
            try? fileManager.removeItem(at: metaURL)
        }
    }
}
