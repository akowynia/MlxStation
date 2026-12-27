import Foundation

public struct DownloadProgress: Sendable, Equatable {
    public let modelId: String
    public let totalBytes: Int64
    public let downloadedBytes: Int64
    public let currentSpeedBytesPerSecond: Double
    public let currentFileName: String
    public let fractionCompleted: Double

    public init(
        modelId: String,
        totalBytes: Int64,
        downloadedBytes: Int64,
        currentSpeedBytesPerSecond: Double,
        currentFileName: String,
        fractionCompleted: Double
    ) {
        self.modelId = modelId
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.currentSpeedBytesPerSecond = currentSpeedBytesPerSecond
        self.currentFileName = currentFileName
        self.fractionCompleted = fractionCompleted
    }
}

