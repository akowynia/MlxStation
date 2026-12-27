import Foundation

public enum MLXStationError: Error, LocalizedError, Sendable, Equatable {
    case storageDisconnected(path: String)
    case volumeUnavailable(path: String)
    case poolNotFound(id: UUID)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case modelNotFound(id: String)
    case directoryCreationFailed(String)
    case permissionDenied(String)
    case databaseError(String)
    case invalidState(String)
    case engineError(String)
    case subprocessFailed(String)
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case generationAborted
    case modelNotLoaded
    case unsupportedModelArchitecture(modelId: String, modelType: String?, reason: String)

    public var errorDescription: String? {
        switch self {
        case .storageDisconnected(let path):
            return "Storage volume is disconnected: \(path)"
        case .volumeUnavailable(let path):
            return "Volume is unavailable: \(path)"
        case .poolNotFound(let id):
            return "Storage pool not found: \(id)"
        case .insufficientDiskSpace(let required, let available):
            return "Insufficient disk space: required \(required) bytes, available \(available) bytes"
        case .modelNotFound(let id):
            return "Model not found: \(id)"
        case .directoryCreationFailed(let message):
            return "Failed to create directory: \(message)"
        case .permissionDenied(let message):
            return "Permission denied: \(message)"
        case .databaseError(let message):
            return "Database error: \(message)"
        case .invalidState(let message):
            return "Invalid state: \(message)"
        case .engineError(let message):
            return "Engine error: \(message)"
        case .subprocessFailed(let message):
            return "Subprocess failed: \(message)"
        case .downloadFailed(let message):
            return "Download failed: \(message)"
        case .checksumMismatch(let expected, let actual):
            return "Checksum mismatch: expected \(expected), got \(actual)"
        case .generationAborted:
            return "Generation was aborted"
        case .modelNotLoaded:
            return "No model is currently loaded"
        case .unsupportedModelArchitecture(let modelId, let modelType, let reason):
            let typeInfo = modelType.map { " (type: \($0))" } ?? ""
            return "Model '\(modelId)'\(typeInfo) cannot be loaded: \(reason)"
        }
    }
}

public typealias StorageError = MLXStationError

