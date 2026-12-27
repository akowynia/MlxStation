import Foundation
import MLXCore

public struct ModelConversionRequest: Sendable, Equatable {
    public let sourceModel: String
    public let targetModelId: String
    public let bits: Int
    public let groupSize: Int
    public let targetPoolId: UUID

    public init(
        sourceModel: String,
        targetModelId: String,
        bits: Int = 4,
        groupSize: Int = 64,
        targetPoolId: UUID
    ) {
        self.sourceModel = sourceModel
        self.targetModelId = targetModelId
        self.bits = bits
        self.groupSize = groupSize
        self.targetPoolId = targetPoolId
    }
}

public enum ModelConversionValidation {
    public static let allowedBits: Set<Int> = [4, 6, 8]
    public static let allowedGroupSizes: Set<Int> = [32, 64, 128]

    /// Validates conversion parameters and computes safe relative & absolute destination paths inside `volumeRoot`.
    public static func validateAndResolveDestination(
        request: ModelConversionRequest,
        volumeRoot: URL
    ) throws -> (source: String, relativePath: String, destinationURL: URL) {
        guard allowedBits.contains(request.bits) else {
            throw MLXStationError.invalidState("Unsupported quantization bit width: \(request.bits). Allowed values: 4, 6, 8.")
        }
        guard allowedGroupSizes.contains(request.groupSize) else {
            throw MLXStationError.invalidState("Unsupported quantization group size: \(request.groupSize). Allowed values: 32, 64, 128.")
        }

        let trimmedSource = request.sourceModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, !trimmedSource.contains("\0") else {
            throw MLXStationError.permissionDenied("Invalid source model specification")
        }

        if trimmedSource.hasPrefix("/") || trimmedSource.hasPrefix("~") {
            let expandedURL = URL(fileURLWithPath: NSString(string: trimmedSource).expandingTildeInPath).standardizedFileURL
            guard !expandedURL.pathComponents.contains("..") else {
                throw MLXStationError.permissionDenied("Invalid path traversal in source model path")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expandedURL.path, isDirectory: &isDir), isDir.boolValue else {
                throw MLXStationError.modelNotFound(id: trimmedSource)
            }
        } else {
            try StoragePoolManager.validateSafeModelId(trimmedSource)
        }

        try StoragePoolManager.validateSafeModelId(request.targetModelId)
        let relativePath = request.targetModelId
        let destinationURL = try StoragePoolManager.validateSafeRelativePath(relativePath, within: volumeRoot)

        return (source: trimmedSource, relativePath: relativePath, destinationURL: destinationURL)
    }

    /// Computes process arguments for invoking `mlx_lm.convert` without any shell interpolation.
    public static func buildArguments(
        source: String,
        destinationURL: URL,
        bits: Int,
        groupSize: Int
    ) -> [String] {
        [
            "-m", "mlx_lm.convert",
            "--hf-path", source,
            "--mlx-path", destinationURL.path,
            "-q",
            "--q-bits", String(bits),
            "--q-group-size", String(groupSize)
        ]
    }
}

public actor ModelConversionService {
    private var activeProcess: Process?
    private var isCancelled = false

    public init() {}

    public func cancel() {
        isCancelled = true
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
    }

    /// Executes `python -m mlx_lm.convert`, streams log lines, and registers the converted model in `storagePoolManager`.
    public nonisolated func convertModel(
        request: ModelConversionRequest,
        storagePoolManager: StoragePoolManager,
        customPythonURL: URL? = nil,
        hfToken: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.performConversion(
                    request: request,
                    storagePoolManager: storagePoolManager,
                    customPythonURL: customPythonURL,
                    hfToken: hfToken,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task {
                    await self.cancel()
                }
            }
        }
    }

    private func performConversion(
        request: ModelConversionRequest,
        storagePoolManager: StoragePoolManager,
        customPythonURL: URL?,
        hfToken: String?,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async {
        isCancelled = false
        do {
            guard let volume = try await storagePoolManager.getVolume(id: request.targetPoolId) else {
                throw MLXStationError.poolNotFound(id: request.targetPoolId)
            }
            guard volume.isAvailable else {
                throw MLXStationError.volumeUnavailable(path: volume.path.path)
            }

            let resolved = try ModelConversionValidation.validateAndResolveDestination(
                request: request,
                volumeRoot: volume.path
            )

            let fm = FileManager.default
            if fm.fileExists(atPath: resolved.destinationURL.path) {
                throw MLXStationError.invalidState("Destination directory already exists for '\(request.targetModelId)'")
            }

            let parentDir = resolved.destinationURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parentDir.path) {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }

            let pythonURL = try SubprocessManager.resolvePythonExecutable(customURL: customPythonURL)
            let args = ModelConversionValidation.buildArguments(
                source: resolved.source,
                destinationURL: resolved.destinationURL,
                bits: request.bits,
                groupSize: request.groupSize
            )

            continuation.yield("Starting conversion: \(resolved.source) -> \(request.targetModelId) (\(request.bits)-bit, group \(request.groupSize))")

            let proc = Process()
            proc.executableURL = pythonURL
            proc.arguments = args

            var env: [String: String] = [
                "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                "HOME": fm.homeDirectoryForCurrentUser.path,
                "PYTHONUNBUFFERED": "1"
            ]
            if let token = hfToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
                env["HF_TOKEN"] = token
            }
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(whereSeparator: \.isNewline) {
                    continuation.yield(String(line))
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(whereSeparator: \.isNewline) {
                    continuation.yield(String(line))
                }
            }

            self.activeProcess = proc
            try proc.run()

            while proc.isRunning {
                if Task.isCancelled || self.isCancelled {
                    proc.terminate()
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            proc.waitUntilExit()

            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            self.activeProcess = nil

            if Task.isCancelled || self.isCancelled {
                try? fm.removeItem(at: resolved.destinationURL)
                continuation.finish(throwing: CancellationError())
                return
            }

            guard proc.terminationStatus == 0 else {
                try? fm.removeItem(at: resolved.destinationURL)
                throw MLXStationError.subprocessFailed("Model conversion exited with status \(proc.terminationStatus)")
            }

            let totalSize = Self.directorySize(at: resolved.destinationURL, fileManager: fm)
            try await storagePoolManager.registerModel(
                id: request.targetModelId,
                storagePoolId: request.targetPoolId,
                relativePath: resolved.relativePath,
                sizeBytes: totalSize,
                quantization: "\(request.bits)-bit"
            )

            continuation.yield("Conversion completed and model '\(request.targetModelId)' registered.")
            continuation.finish()
        } catch {
            self.activeProcess = nil
            continuation.finish(throwing: error)
        }
    }

    private static func directorySize(at url: URL, fileManager: FileManager) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
