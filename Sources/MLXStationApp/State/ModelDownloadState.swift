import Foundation
import Observation
import MLXHub

public enum DownloadHistoryStatus: Codable, Sendable, Equatable {
    case inProgress
    case completed
    case failed(String)
    case cancelled
}

public struct DownloadHistoryItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let modelId: String
    public let date: Date
    public var totalBytes: Int64
    public var status: DownloadHistoryStatus

    public init(
        id: UUID = UUID(),
        modelId: String,
        date: Date = Date(),
        totalBytes: Int64 = 0,
        status: DownloadHistoryStatus = .inProgress
    ) {
        self.id = id
        self.modelId = modelId
        self.date = date
        self.totalBytes = totalBytes
        self.status = status
    }
}

@Observable
public final class ModelDownloadState: @unchecked Sendable {
    public var activeDownloads: [String: DownloadProgress] = [:]
    public var failedDownloads: [String: String] = [:]
    public var completedModelIds: Set<String> = []
    public var downloadCounts: [String: Int] = [:]
    public var history: [DownloadHistoryItem] = []

    public init() {}

    public func updateProgress(_ progress: DownloadProgress) {
        activeDownloads[progress.modelId] = progress
        failedDownloads.removeValue(forKey: progress.modelId)

        if let index = history.firstIndex(where: { $0.modelId == progress.modelId && $0.status == .inProgress }) {
            history[index].totalBytes = progress.totalBytes
        }
    }

    public func recordDownloadStarted(modelId: String, totalBytes: Int64 = 0) {
        downloadCounts[modelId, default: 0] += 1
        let item = DownloadHistoryItem(
            modelId: modelId,
            date: Date(),
            totalBytes: totalBytes,
            status: .inProgress
        )
        history.insert(item, at: 0)
    }

    public func markCompleted(modelId: String) {
        let lastBytes = activeDownloads[modelId]?.totalBytes ?? 0
        activeDownloads.removeValue(forKey: modelId)
        failedDownloads.removeValue(forKey: modelId)
        completedModelIds.insert(modelId)

        if let index = history.firstIndex(where: { $0.modelId == modelId && $0.status == .inProgress }) {
            history[index].status = .completed
            if history[index].totalBytes == 0 {
                history[index].totalBytes = lastBytes
            }
        }
    }

    public func markFailed(modelId: String, error: String) {
        activeDownloads.removeValue(forKey: modelId)
        failedDownloads[modelId] = error

        if let index = history.firstIndex(where: { $0.modelId == modelId && $0.status == .inProgress }) {
            history[index].status = .failed(error)
        }
    }

    public func markCancelled(modelId: String) {
        activeDownloads.removeValue(forKey: modelId)
        failedDownloads.removeValue(forKey: modelId)

        if let index = history.firstIndex(where: { $0.modelId == modelId && $0.status == .inProgress }) {
            history[index].status = .cancelled
        }
    }

    public func isDownloading(modelId: String) -> Bool {
        activeDownloads[modelId] != nil
    }

    public func progress(for modelId: String) -> DownloadProgress? {
        activeDownloads[modelId]
    }

    public func downloadCount(for modelId: String) -> Int {
        downloadCounts[modelId] ?? 0
    }

    public func clearHistory() {
        history.removeAll(where: { $0.status != .inProgress })
    }
}
