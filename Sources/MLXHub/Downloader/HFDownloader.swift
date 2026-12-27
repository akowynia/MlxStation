import Foundation
import MLXCore

private final class DownloadDelegateBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let allowedAuthHost: String?
    private let onBytesWritten: @Sendable (Int64) -> Void
    private let lock = NSLock()

    private var continuation: CheckedContinuation<URL, Error>?
    private var movedFileURL: URL?
    private var lastReportTime: Date = .distantPast
    private var httpError: Error?

    init(
        destinationURL: URL,
        allowedAuthHost: String?,
        onBytesWritten: @escaping @Sendable (Int64) -> Void
    ) {
        self.destinationURL = destinationURL
        self.allowedAuthHost = allowedAuthHost?.lowercased()
        self.onBytesWritten = onBytesWritten
    }

    func runDownload(
        configuration: URLSessionConfiguration,
        request: URLRequest? = nil,
        resumeData: Data? = nil
    ) async throws -> URL {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                self.continuation = cont
                lock.unlock()

                let task: URLSessionDownloadTask
                if let resumeData {
                    task = session.downloadTask(withResumeData: resumeData)
                } else if let request {
                    task = session.downloadTask(with: request)
                } else {
                    lock.lock()
                    let c = self.continuation
                    self.continuation = nil
                    lock.unlock()
                    c?.resume(throwing: MLXStationError.downloadFailed("Missing download request"))
                    return
                }
                task.resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var nextRequest = request
        let targetHost = request.url?.host?.lowercased()
        if let allowed = allowedAuthHost, targetHost != allowed {
            nextRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(nextRequest)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldReport = now.timeIntervalSince(lastReportTime) >= 0.1
        if shouldReport {
            lastReportTime = now
        }
        lock.unlock()

        if shouldReport {
            onBytesWritten(totalBytesWritten)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let httpResp = downloadTask.response as? HTTPURLResponse, httpResp.statusCode >= 400 {
            lock.lock()
            self.httpError = MLXStationError.downloadFailed("HTTP \(httpResp.statusCode)")
            lock.unlock()
            return
        }

        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destinationURL.path) {
                try? fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            lock.lock()
            self.movedFileURL = destinationURL
            lock.unlock()
        } catch {
            lock.lock()
            self.httpError = error
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let cont = self.continuation
        self.continuation = nil
        let moveErr = self.httpError
        let finalURL = self.movedFileURL
        lock.unlock()

        if let error {
            cont?.resume(throwing: error)
        } else if let moveErr {
            cont?.resume(throwing: moveErr)
        } else if let finalURL {
            cont?.resume(returning: finalURL)
        } else {
            cont?.resume(throwing: MLXStationError.downloadFailed("Missing downloaded file"))
        }
    }
}

public actor HFDownloader {
    private let storagePoolManager: StoragePoolManager
    private let volumeRepository: VolumeRepository
    private let hubClient: HFHubClient
    private let session: URLSession
    private let checksumValidator: ModelChecksumValidator
    private let maxConcurrentDownloads: Int
    private let maxRetries: Int

    public init(
        storagePoolManager: StoragePoolManager,
        volumeRepository: VolumeRepository,
        hubClient: HFHubClient = HFHubClient(),
        session: URLSession = .shared,
        maxConcurrentDownloads: Int = 3,
        maxRetries: Int = 5
    ) {
        self.storagePoolManager = storagePoolManager
        self.volumeRepository = volumeRepository
        self.hubClient = hubClient
        self.session = session
        self.checksumValidator = ModelChecksumValidator()
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maxRetries = max(1, maxRetries)
    }

    public nonisolated func downloadModel(
        modelId: String,
        targetPoolId: UUID? = nil
    ) -> AsyncThrowingStream<DownloadProgress, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try StoragePoolManager.validateSafeModelId(modelId)

                    // 1. Fetch metadata
                    let card = try await hubClient.fetchModelDetails(modelId: modelId)
                    let totalSize = card.totalSizeBytes

                    // 2. Pre-flight check with storage pool manager
                    let (canFit, targetPool) = try await storagePoolManager.canFitModel(
                        sizeBytes: totalSize,
                        targetPoolId: targetPoolId
                    )
                    guard canFit else {
                        throw MLXStationError.insufficientDiskSpace(
                            required: totalSize,
                            available: targetPool.freeSpaceBytes
                        )
                    }

                    let relativePath = "models/\(modelId)"
                    let modelDirectory = targetPool.path.appendingPathComponent(relativePath)
                    try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

                    let tracker = DownloadTaskTracker(modelId: modelId, totalBytes: totalSize)
                    let siblings = card.siblings

                    // 3. Concurrent downloads with bounded parallelism
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        var inFlight = 0
                        for sibling in siblings {
                            if inFlight >= self.maxConcurrentDownloads {
                                try await group.next()
                                inFlight -= 1
                            }

                            group.addTask {
                                try await self.downloadSiblingFile(
                                    modelId: modelId,
                                    sibling: sibling,
                                    modelDirectory: modelDirectory,
                                    tracker: tracker,
                                    progressContinuation: continuation
                                )
                            }
                            inFlight += 1
                        }

                        try await group.waitForAll()
                    }

                    // 4. Register downloaded model in repository
                    let record = RegisteredModelRecord(
                        id: modelId,
                        storagePoolId: targetPool.id,
                        relativePath: relativePath,
                        sizeBytes: totalSize,
                        quantization: card.quantization,
                        contextLength: nil,
                        createdAt: Date()
                    )
                    try await volumeRepository.insertModel(record)

                    let finalProgress = await tracker.currentProgress()
                    continuation.yield(finalProgress)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func downloadSiblingFile(
        modelId: String,
        sibling: HFModelSibling,
        modelDirectory: URL,
        tracker: DownloadTaskTracker,
        progressContinuation: AsyncThrowingStream<DownloadProgress, Error>.Continuation
    ) async throws {
        let destinationURL = try StoragePoolManager.validateSafeRelativePath(
            sibling.rfilename,
            within: modelDirectory
        )
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = destinationURL.appendingPathExtension("download")

        // If file already exists and is complete, skip or verify
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            if let expectedSHA = sibling.lfs?.sha256 {
                let isValid = (try? checksumValidator.validate(fileAt: destinationURL, expectedSHA256: expectedSHA)) ?? false
                if isValid {
                    await tracker.addBytes(sibling.effectiveSize)
                    let p = await tracker.currentProgress()
                    progressContinuation.yield(p)
                    return
                }
            } else {
                let attr = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
                let fileSize = (attr?[.size] as? Int64) ?? 0
                if fileSize > 0 && (sibling.effectiveSize == 0 || fileSize == sibling.effectiveSize) {
                    await tracker.addBytes(sibling.effectiveSize)
                    let p = await tracker.currentProgress()
                    progressContinuation.yield(p)
                    return
                }
            }
        }

        await tracker.setCurrentFile(sibling.rfilename)

        let downloadURL = await hubClient.resolveDownloadURL(modelId: modelId, fileName: sibling.rfilename)
        let allowedAuthHost = await hubClient.allowedAuthHost
        var attempt = 0
        var downloadedSuccessfully = false

        while attempt < maxRetries && !downloadedSuccessfully {
            attempt += 1
            do {
                var movedTempURL: URL? = nil

                let makeProgressReporter: @Sendable (Int64) -> Void = { bytesWritten in
                    Task {
                        await tracker.updateInFlightBytes(forFileName: sibling.rfilename, bytesWritten: bytesWritten)
                        let p = await tracker.currentProgress()
                        progressContinuation.yield(p)
                    }
                }

                if let resumeData = await tracker.getResumeData(forFileName: sibling.rfilename) {
                    do {
                        let bridge = DownloadDelegateBridge(
                            destinationURL: tempURL,
                            allowedAuthHost: allowedAuthHost,
                            onBytesWritten: makeProgressReporter
                        )
                        movedTempURL = try await bridge.runDownload(
                            configuration: session.configuration,
                            resumeData: resumeData
                        )
                        await tracker.clearResumeData(forFileName: sibling.rfilename)
                    } catch {
                        await tracker.clearResumeData(forFileName: sibling.rfilename)
                        await tracker.resetInFlightBytes(forFileName: sibling.rfilename)
                    }
                }

                if movedTempURL == nil {
                    let request = await hubClient.makeDownloadRequest(for: downloadURL)
                    let bridge = DownloadDelegateBridge(
                        destinationURL: tempURL,
                        allowedAuthHost: allowedAuthHost,
                        onBytesWritten: makeProgressReporter
                    )
                    movedTempURL = try await bridge.runDownload(
                        configuration: session.configuration,
                        request: request
                    )
                }

                guard movedTempURL != nil else {
                    throw MLXStationError.downloadFailed("Missing downloaded file source")
                }

                // Validate checksum if SHA256 is declared in LFS
                if let expectedSHA = sibling.lfs?.sha256 {
                    let isValid = try checksumValidator.validate(fileAt: tempURL, expectedSHA256: expectedSHA)
                    guard isValid else {
                        let actualSHA = try checksumValidator.computeSHA256(forFileAt: tempURL)
                        try? FileManager.default.removeItem(at: tempURL)
                        throw MLXStationError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                    }
                }

                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try? FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: destinationURL)

                let finalSize: Int64 = {
                    if sibling.effectiveSize > 0 { return sibling.effectiveSize }
                    let attr = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
                    return (attr?[.size] as? Int64) ?? 0
                }()
                await tracker.markFileCompleted(fileName: sibling.rfilename, totalFileBytes: finalSize)
                let currentProgress = await tracker.currentProgress()
                progressContinuation.yield(currentProgress)

                downloadedSuccessfully = true
            } catch {
                await tracker.resetInFlightBytes(forFileName: sibling.rfilename)
                if let resumeData = (error as? URLError)?.downloadTaskResumeData ??
                    (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                    await tracker.saveResumeData(resumeData, forFileName: sibling.rfilename)
                }

                if attempt >= maxRetries {
                    if FileManager.default.fileExists(atPath: tempURL.path) {
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                    throw error
                }

                // Exponential backoff
                let backoffNanos = UInt64(pow(2.0, Double(attempt - 1)) * 500_000_000) // 0.5s, 1s, 2s, 4s...
                try? await Task.sleep(nanoseconds: backoffNanos)
            }
        }
    }
}
