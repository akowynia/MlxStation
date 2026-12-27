import Foundation
import GRDB

public struct StoragePoolRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "storage_pools"

    public var id: UUID
    public var path: String
    public var alias: String
    public var isDefault: Bool
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case path
        case alias
        case isDefault = "is_default"
        case createdAt = "created_at"
    }

    public init(
        id: UUID = UUID(),
        path: String,
        alias: String,
        isDefault: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.alias = alias
        self.isDefault = isDefault
        self.createdAt = createdAt
    }
}

public struct RegisteredModelRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "registered_models"

    public var id: String
    public var storagePoolId: UUID
    public var relativePath: String
    public var sizeBytes: Int64
    public var quantization: String?
    public var contextLength: Int?
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case storagePoolId = "storage_pool_id"
        case relativePath = "relative_path"
        case sizeBytes = "size_bytes"
        case quantization
        case contextLength = "context_length"
        case createdAt = "created_at"
    }

    public init(
        id: String,
        storagePoolId: UUID,
        relativePath: String,
        sizeBytes: Int64,
        quantization: String? = nil,
        contextLength: Int? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.storagePoolId = storagePoolId
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.quantization = quantization
        self.contextLength = contextLength
        self.createdAt = createdAt
    }
}

public struct RequestTelemetryRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "request_telemetry"

    public var id: UUID
    public var timestamp: Date
    public var modelId: String
    public var clientApp: String
    public var promptTokens: Int
    public var completionTokens: Int
    public var ttftMs: Double
    public var generationTps: Double
    public var totalDurationMs: Double
    public var peakMemoryBytes: Int64
    public var engineType: String

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case modelId = "model_id"
        case clientApp = "client_app"
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case ttftMs = "ttft_ms"
        case generationTps = "generation_tps"
        case totalDurationMs = "total_duration_ms"
        case peakMemoryBytes = "peak_memory_bytes"
        case engineType = "engine_type"
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        modelId: String,
        clientApp: String,
        promptTokens: Int,
        completionTokens: Int,
        ttftMs: Double,
        generationTps: Double,
        totalDurationMs: Double,
        peakMemoryBytes: Int64,
        engineType: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.modelId = modelId
        self.clientApp = clientApp
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.ttftMs = ttftMs
        self.generationTps = generationTps
        self.totalDurationMs = totalDurationMs
        self.peakMemoryBytes = peakMemoryBytes
        self.engineType = engineType
    }
}

