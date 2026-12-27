import Foundation

public actor DownloadTaskTracker {
    public let modelId: String
    public let totalBytes: Int64
    private var completedBytesTotal: Int64 = 0
    private var inFlightBytesByFile: [String: Int64] = [:]
    private var currentFileName: String = ""
    private var resumeDataMap: [String: Data] = [:]

    private var speedCalculationTime: Date = Date()
    private var bytesAtLastSpeedCalculation: Int64 = 0
    private var currentSpeed: Double = 0.0

    public var downloadedBytes: Int64 {
        let inFlightSum = inFlightBytesByFile.values.reduce(0, +)
        return min(totalBytes, completedBytesTotal + inFlightSum)
    }

    public init(modelId: String, totalBytes: Int64) {
        self.modelId = modelId
        self.totalBytes = max(totalBytes, 1)
    }

    public func setCurrentFile(_ fileName: String) {
        self.currentFileName = fileName
    }

    public func addBytes(_ bytes: Int64) {
        completedBytesTotal += max(0, bytes)
        updateSpeed()
    }

    public func setDownloadedBytes(_ bytes: Int64) {
        completedBytesTotal = max(0, bytes)
        inFlightBytesByFile.removeAll()
        updateSpeed()
    }

    public func updateInFlightBytes(forFileName fileName: String, bytesWritten: Int64) {
        self.currentFileName = fileName
        inFlightBytesByFile[fileName] = max(0, bytesWritten)
        updateSpeed()
    }

    public func markFileCompleted(fileName: String, totalFileBytes: Int64) {
        inFlightBytesByFile.removeValue(forKey: fileName)
        completedBytesTotal += max(0, totalFileBytes)
        updateSpeed()
    }

    public func resetInFlightBytes(forFileName fileName: String) {
        inFlightBytesByFile.removeValue(forKey: fileName)
        updateSpeed()
    }

    public func saveResumeData(_ data: Data, forFileName fileName: String) {
        resumeDataMap[fileName] = data
    }

    public func getResumeData(forFileName fileName: String) -> Data? {
        resumeDataMap[fileName]
    }

    public func clearResumeData(forFileName fileName: String) {
        resumeDataMap.removeValue(forKey: fileName)
    }

    private func updateSpeed() {
        let currentDownloaded = downloadedBytes
        let now = Date()
        let elapsed = now.timeIntervalSince(speedCalculationTime)
        if elapsed >= 0.5 {
            let deltaBytes = max(0, currentDownloaded - bytesAtLastSpeedCalculation)
            if elapsed > 0 {
                let instantSpeed = Double(deltaBytes) / elapsed
                // Exponential moving average
                if currentSpeed == 0.0 {
                    currentSpeed = instantSpeed
                } else {
                    currentSpeed = (currentSpeed * 0.7) + (instantSpeed * 0.3)
                }
            }
            bytesAtLastSpeedCalculation = currentDownloaded
            speedCalculationTime = now
        }
    }

    public func currentProgress() -> DownloadProgress {
        let currentDownloaded = downloadedBytes
        let fraction = min(1.0, max(0.0, Double(currentDownloaded) / Double(totalBytes)))
        return DownloadProgress(
            modelId: modelId,
            totalBytes: totalBytes,
            downloadedBytes: currentDownloaded,
            currentSpeedBytesPerSecond: max(0.0, currentSpeed),
            currentFileName: currentFileName,
            fractionCompleted: fraction
        )
    }
}

