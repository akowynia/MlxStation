import Foundation
import MLXCore

// MARK: - Configuration & State DTOs

public enum LoRADatasetFormat: String, Codable, Sendable, Equatable {
    case chat
    case completions
    case text
    case unknown
}

public struct LoRADatasetValidationResult: Codable, Sendable, Equatable {
    public let isValid: Bool
    public let format: LoRADatasetFormat
    public let trainLineCount: Int
    public let validLineCount: Int
    public let errors: [String]

    public init(
        isValid: Bool,
        format: LoRADatasetFormat,
        trainLineCount: Int,
        validLineCount: Int,
        errors: [String]
    ) {
        self.isValid = isValid
        self.format = format
        self.trainLineCount = trainLineCount
        self.validLineCount = validLineCount
        self.errors = errors
    }
}

public struct LoRATrainingConfig: Codable, Sendable, Equatable {
    public let modelId: String
    public let datasetDirectoryPath: String
    public let adapterName: String
    public let targetPoolId: UUID?
    public let loraRank: Int
    public let numLayers: Int
    public let learningRate: Double
    public let batchSize: Int
    public let iterations: Int
    public let useQLoRA: Bool
    public let stepsPerReport: Int
    public let stepsPerEval: Int

    public init(
        modelId: String,
        datasetDirectoryPath: String,
        adapterName: String,
        targetPoolId: UUID? = nil,
        loraRank: Int = 8,
        numLayers: Int = 16,
        learningRate: Double = 1e-5,
        batchSize: Int = 2,
        iterations: Int = 200,
        useQLoRA: Bool = false,
        stepsPerReport: Int = 10,
        stepsPerEval: Int = 50
    ) {
        self.modelId = modelId
        self.datasetDirectoryPath = datasetDirectoryPath
        self.adapterName = adapterName
        self.targetPoolId = targetPoolId
        self.loraRank = loraRank
        self.numLayers = numLayers
        self.learningRate = learningRate
        self.batchSize = batchSize
        self.iterations = iterations
        self.useQLoRA = useQLoRA
        self.stepsPerReport = stepsPerReport
        self.stepsPerEval = stepsPerEval
    }

    public func validate() throws {
        let trimmedModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty, !trimmedModel.contains("\0") else {
            throw MLXStationError.invalidState("Model identifier must not be empty")
        }
        let trimmedAdapter = adapterName.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !trimmedAdapter.isEmpty,
              trimmedAdapter.count <= 64,
              trimmedAdapter != ".",
              trimmedAdapter != "..",
              trimmedAdapter.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) else {
            throw MLXStationError.permissionDenied("Invalid adapter name; use only letters, digits, '.', '_', or '-'")
        }
        guard (2...128).contains(loraRank) else {
            throw MLXStationError.invalidState("LoRA rank must be between 2 and 128")
        }
        guard (1...128).contains(numLayers) else {
            throw MLXStationError.invalidState("Number of LoRA layers must be between 1 and 128")
        }
        guard learningRate >= 1e-7 && learningRate <= 1e-1 else {
            throw MLXStationError.invalidState("Learning rate must be between 1e-7 and 1e-1")
        }
        guard (1...64).contains(batchSize) else {
            throw MLXStationError.invalidState("Batch size must be between 1 and 64")
        }
        guard (1...50_000).contains(iterations) else {
            throw MLXStationError.invalidState("Iterations must be between 1 and 50000")
        }
        guard stepsPerReport >= 1, stepsPerEval >= 1 else {
            throw MLXStationError.invalidState("Reporting and evaluation step intervals must be at least 1")
        }
    }
}

public struct LoRAMetricPoint: Codable, Sendable, Equatable {
    public let iteration: Int
    public let trainLoss: Double?
    public let valLoss: Double?
    public let tokensPerSec: Double?
    public let peakMemoryGB: Double?
    public let timestamp: Date

    public init(
        iteration: Int,
        trainLoss: Double? = nil,
        valLoss: Double? = nil,
        tokensPerSec: Double? = nil,
        peakMemoryGB: Double? = nil,
        timestamp: Date = Date()
    ) {
        self.iteration = iteration
        self.trainLoss = trainLoss
        self.valLoss = valLoss
        self.tokensPerSec = tokensPerSec
        self.peakMemoryGB = peakMemoryGB
        self.timestamp = timestamp
    }
}

public enum LoRAJobState: String, Codable, Sendable, Equatable {
    case queued
    case running
    case completed
    case failed
    case cancelled
}

public struct LoRAJobRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let modelId: String
    public let adapterName: String
    public let adapterOutputPath: String
    public var state: LoRAJobState
    public var metrics: [LoRAMetricPoint]
    public var recentLogs: [String]
    public var errorMessage: String?
    public let startedAt: Date
    public var finishedAt: Date?

    public init(
        id: String = UUID().uuidString,
        modelId: String,
        adapterName: String,
        adapterOutputPath: String,
        state: LoRAJobState = .queued,
        metrics: [LoRAMetricPoint] = [],
        recentLogs: [String] = [],
        errorMessage: String? = nil,
        startedAt: Date = Date(),
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.modelId = modelId
        self.adapterName = adapterName
        self.adapterOutputPath = adapterOutputPath
        self.state = state
        self.metrics = metrics
        self.recentLogs = recentLogs
        self.errorMessage = errorMessage
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

// MARK: - Dataset Validator

public enum LoRADatasetValidator {
    public static let maxFileSizeBytes: Int64 = 100 * 1024 * 1024 // 100 MB safety cap

    public static func validateDatasetDirectory(_ directoryURL: URL) -> LoRADatasetValidationResult {
        var errors: [String] = []
        let rawPath = directoryURL.path
        guard !rawPath.isEmpty, !rawPath.contains("\0"), !directoryURL.pathComponents.contains("..") else {
            return LoRADatasetValidationResult(
                isValid: false,
                format: .unknown,
                trainLineCount: 0,
                validLineCount: 0,
                errors: ["Invalid dataset directory path"]
            )
        }

        let fm = FileManager.default
        let resolvedDir = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedDir.path, isDirectory: &isDir), isDir.boolValue else {
            return LoRADatasetValidationResult(
                isValid: false,
                format: .unknown,
                trainLineCount: 0,
                validLineCount: 0,
                errors: ["Dataset directory does not exist"]
            )
        }

        let trainURL = resolvedDir.appendingPathComponent("train.jsonl")
        guard fm.fileExists(atPath: trainURL.path) else {
            return LoRADatasetValidationResult(
                isValid: false,
                format: .unknown,
                trainLineCount: 0,
                validLineCount: 0,
                errors: ["Required file 'train.jsonl' is missing"]
            )
        }

        var detectedFormat: LoRADatasetFormat = .unknown
        let trainCheck = validateJSONLFile(trainURL, within: resolvedDir, expectedFormat: nil)
        if !trainCheck.errors.isEmpty {
            errors.append(contentsOf: trainCheck.errors.map { "train.jsonl: \($0)" })
        }
        detectedFormat = trainCheck.format

        var validCount = 0
        let validURL = resolvedDir.appendingPathComponent("valid.jsonl")
        if fm.fileExists(atPath: validURL.path) {
            let validCheck = validateJSONLFile(
                validURL,
                within: resolvedDir,
                expectedFormat: detectedFormat == .unknown ? nil : detectedFormat
            )
            validCount = validCheck.lineCount
            if !validCheck.errors.isEmpty {
                errors.append(contentsOf: validCheck.errors.map { "valid.jsonl: \($0)" })
            }
        }

        return LoRADatasetValidationResult(
            isValid: errors.isEmpty && trainCheck.lineCount > 0,
            format: detectedFormat,
            trainLineCount: trainCheck.lineCount,
            validLineCount: validCount,
            errors: errors.map { SecretRedactor.redact($0, maxLength: 300) }
        )
    }

    private static func validateJSONLFile(
        _ fileURL: URL,
        within rootDir: URL,
        expectedFormat: LoRADatasetFormat?
    ) -> (format: LoRADatasetFormat, lineCount: Int, errors: [String]) {
        var errors: [String] = []
        let rootResolved = rootDir.resolvingSymlinksInPath()
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"

        var statBuf = stat()
        if lstat(fileURL.path, &statBuf) == 0 && (statBuf.st_mode & S_IFMT) == S_IFLNK {
            let target = fileURL.resolvingSymlinksInPath()
            if !target.path.hasPrefix(rootPrefix) {
                return (.unknown, 0, ["Symlink target escapes dataset directory"])
            }
        }

        let resolvedFile = fileURL.resolvingSymlinksInPath()
        guard resolvedFile.path.hasPrefix(rootPrefix) else {
            return (.unknown, 0, ["File escapes dataset directory boundary"])
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: resolvedFile.path)
            let size = (attrs[.size] as? Int64) ?? 0
            if size == 0 {
                return (.unknown, 0, ["File is empty"])
            }
            if size > maxFileSizeBytes {
                return (.unknown, 0, ["File exceeds 100 MB safety limit"])
            }

            let data = try Data(contentsOf: resolvedFile)
            guard let text = String(data: data, encoding: .utf8) else {
                return (.unknown, 0, ["File is not valid UTF-8"])
            }

            var currentFormat: LoRADatasetFormat = expectedFormat ?? .unknown
            var lineCount = 0
            let lines = text.components(separatedBy: .newlines)
            for (idx, rawLine) in lines.enumerated() {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                lineCount += 1

                guard let lineData = line.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    errors.append("Line \(idx + 1) is not a valid JSON object")
                    if errors.count >= 5 { break }
                    continue
                }

                let entryFormat = detectEntryFormat(obj)
                if entryFormat == .unknown {
                    errors.append("Line \(idx + 1) does not match chat, completions, or text schema")
                    if errors.count >= 5 { break }
                    continue
                }

                if currentFormat == .unknown {
                    currentFormat = entryFormat
                } else if currentFormat != entryFormat {
                    errors.append("Line \(idx + 1) mixes dataset formats (\(currentFormat.rawValue) vs \(entryFormat.rawValue))")
                    if errors.count >= 5 { break }
                }
            }

            if lineCount == 0 {
                errors.append("No JSONL entries found")
            }

            return (currentFormat, lineCount, errors)
        } catch {
            return (.unknown, 0, [SecretRedactor.redact(error.localizedDescription, maxLength: 200)])
        }
    }

    private static func detectEntryFormat(_ obj: [String: Any]) -> LoRADatasetFormat {
        if let messages = obj["messages"] as? [[String: Any]], !messages.isEmpty {
            let validMessages = messages.allSatisfy { msg in
                if let role = msg["role"] as? String, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let content = msg["content"] as? String {
                    _ = content
                    return true
                }
                return false
            }
            if validMessages { return .chat }
        }
        if let prompt = obj["prompt"] as? String,
           let completion = obj["completion"] as? String,
           !prompt.isEmpty, !completion.isEmpty {
            return .completions
        }
        if let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text
        }
        return .unknown
    }
}

// MARK: - Live Metric Parser

public enum LoRALogMetricParser {
    public static func parseLine(_ line: String, timestamp: Date = Date()) -> LoRAMetricPoint? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Standard mlx_lm.lora output:
        // "Iter 10: Train loss 2.345, Learning Rate 1.000e-05, It/sec 1.23, Tokens/sec 456.7, Trained Tokens 1200, Peak mem 8.42 GB"
        // "Iter 50: Val loss 1.987, Val took 1.234s"
        if let iter = firstMatchDouble(pattern: #"(?i)\biter(?:ation)?[\s:=]+(\d+)"#, in: trimmed).map(Int.init) {
            let trainLoss = firstMatchDouble(pattern: #"(?i)train[_\s]+loss[\s:=]+([0-9]+(?:\.[0-9]+)?)"#, in: trimmed)
            let valLoss = firstMatchDouble(pattern: #"(?i)val[_\s]+loss[\s:=]+([0-9]+(?:\.[0-9]+)?)"#, in: trimmed)
            let tokensPerSec = firstMatchDouble(pattern: #"(?i)tokens(?:\/sec|_per_sec)[\s:=]+([0-9]+(?:\.[0-9]+)?)"#, in: trimmed)
            let peakMem = firstMatchDouble(pattern: #"(?i)peak[_\s]+mem(?:ory)?[\s:=]+([0-9]+(?:\.[0-9]+)?)"#, in: trimmed)

            if trainLoss != nil || valLoss != nil || tokensPerSec != nil || peakMem != nil {
                return LoRAMetricPoint(
                    iteration: iter,
                    trainLoss: trainLoss,
                    valLoss: valLoss,
                    tokensPerSec: tokensPerSec,
                    peakMemoryGB: peakMem,
                    timestamp: timestamp
                )
            }
        }
        return nil
    }

    private static func firstMatchDouble(pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[captureRange])
    }
}

// MARK: - LoRATrainingService Actor

public actor LoRATrainingService {
    private static let maxRecentLogLines = 200
    private var jobs: [String: LoRAJobRecord] = [:]
    private var activeProcesses: [String: Process] = [:]
    private var cancelledJobIds: Set<String> = []

    public init() {}

    public func listJobs() -> [LoRAJobRecord] {
        Array(jobs.values).sorted { $0.startedAt > $1.startedAt }
    }

    public func getJob(id: String) -> LoRAJobRecord? {
        jobs[id]
    }

    public func cancelJob(id: String) -> Bool {
        cancelledJobIds.insert(id)
        if let proc = activeProcesses[id], proc.isRunning {
            proc.terminate()
        }
        guard var job = jobs[id] else { return false }
        if job.state == .queued || job.state == .running {
            job.state = .cancelled
            job.finishedAt = Date()
            jobs[id] = job
            return true
        }
        return false
    }

    public static func buildTrainArguments(
        config: LoRATrainingConfig,
        modelPath: String,
        adapterOutputURL: URL,
        configYAMLURL: URL?
    ) -> [String] {
        var args: [String] = [
            "-m", "mlx_lm.lora",
            "--train",
            "--model", modelPath,
            "--data", config.datasetDirectoryPath,
            "--adapter-path", adapterOutputURL.path,
            "--iters", String(config.iterations),
            "--batch-size", String(config.batchSize),
            "--learning-rate", String(config.learningRate),
            "--num-layers", String(config.numLayers),
            "--steps-per-report", String(config.stepsPerReport),
            "--steps-per-eval", String(config.stepsPerEval)
        ]
        if let configYAMLURL {
            args += ["--config", configYAMLURL.path]
        }
        return args
    }

    public func startTraining(
        config: LoRATrainingConfig,
        modelPath: String,
        storagePoolManager: StoragePoolManager,
        customPythonURL: URL? = nil
    ) async throws -> LoRAJobRecord {
        try config.validate()

        let datasetURL = URL(fileURLWithPath: config.datasetDirectoryPath).standardizedFileURL
        let validation = LoRADatasetValidator.validateDatasetDirectory(datasetURL)
        guard validation.isValid else {
            let reason = validation.errors.joined(separator: "; ")
            throw MLXStationError.invalidState("Dataset validation failed: \(reason)")
        }

        let targetVolume: StorageVolume
        if let poolId = config.targetPoolId, let vol = try await storagePoolManager.getVolume(id: poolId) {
            targetVolume = vol
        } else {
            let volumes = try await storagePoolManager.listVolumes()
            if let defaultVol = volumes.first(where: { $0.isDefault }) ?? volumes.first {
                targetVolume = defaultVol
            } else {
                throw MLXStationError.invalidState("No available storage pool found for saving LoRA adapter")
            }
        }

        guard targetVolume.isAvailable else {
            throw MLXStationError.volumeUnavailable(path: targetVolume.path.path)
        }

        let adapterRelative = "adapters/\(config.adapterName)"
        let adapterURL = try StoragePoolManager.validateSafeRelativePath(adapterRelative, within: targetVolume.path)
        try FileManager.default.createDirectory(at: adapterURL, withIntermediateDirectories: true)

        let yamlURL = adapterURL.appendingPathComponent("lora_config.yaml")
        let yamlContent = """
        lora_parameters:
          rank: \(config.loraRank)
          alpha: \(config.loraRank * 2)
          dropout: 0.0
          scale: 2.0
        """
        try yamlContent.write(to: yamlURL, atomically: true, encoding: .utf8)

        let pythonURL = try SubprocessManager.resolvePythonExecutable(customURL: customPythonURL)
        let jobId = UUID().uuidString
        let record = LoRAJobRecord(
            id: jobId,
            modelId: config.modelId,
            adapterName: config.adapterName,
            adapterOutputPath: adapterURL.path,
            state: .running,
            metrics: [],
            recentLogs: [SecretRedactor.redact("Validated dataset (\(validation.format.rawValue)): \(validation.trainLineCount) train, \(validation.validLineCount) valid rows.")]
        )
        jobs[jobId] = record

        let args = Self.buildTrainArguments(
            config: config,
            modelPath: modelPath,
            adapterOutputURL: adapterURL,
            configYAMLURL: yamlURL
        )

        Task {
            await self.runTrainingProcess(jobId: jobId, pythonURL: pythonURL, arguments: args)
        }

        return record
    }

    public func fuseAdapter(
        modelPath: String,
        adapterPath: String,
        outputModelId: String,
        targetPoolId: UUID?,
        dequantize: Bool = false,
        storagePoolManager: StoragePoolManager,
        customPythonURL: URL? = nil
    ) async throws -> String {
        try StoragePoolManager.validateSafeModelId(outputModelId)
        guard !adapterPath.contains("\0"), !adapterPath.contains("..") else {
            throw MLXStationError.permissionDenied("Invalid adapter path")
        }
        guard FileManager.default.fileExists(atPath: adapterPath) else {
            throw MLXStationError.invalidState("Adapter directory does not exist")
        }

        let targetVolume: StorageVolume
        if let poolId = targetPoolId, let vol = try await storagePoolManager.getVolume(id: poolId) {
            targetVolume = vol
        } else {
            let volumes = try await storagePoolManager.listVolumes()
            if let defaultVol = volumes.first(where: { $0.isDefault }) ?? volumes.first {
                targetVolume = defaultVol
            } else {
                throw MLXStationError.invalidState("No available storage pool found for fused model")
            }
        }

        let destURL = try StoragePoolManager.validateSafeRelativePath(outputModelId, within: targetVolume.path)
        let pythonURL = try SubprocessManager.resolvePythonExecutable(customURL: customPythonURL)

        var args = [
            "-m", "mlx_lm.fuse",
            "--model", modelPath,
            "--adapter-path", adapterPath,
            "--save-path", destURL.path
        ]
        if dequantize {
            args.append("--dequantize")
        }

        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe

        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? "Fuse failed"
            throw MLXStationError.subprocessFailed(SecretRedactor.redact(errText, maxLength: 512))
        }

        return destURL.path
    }

    private func runTrainingProcess(jobId: String, pythonURL: URL, arguments: [String]) async {
        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = arguments

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        activeProcesses[jobId] = proc

        do {
            try proc.run()
        } catch {
            activeProcesses.removeValue(forKey: jobId)
            updateJobFailure(jobId: jobId, message: error.localizedDescription)
            return
        }

        let handle = pipe.fileHandleForReading
        var lineBuffer = Data()
        while proc.isRunning || handle.availableData.count > 0 {
            let chunk = handle.availableData
            if chunk.isEmpty {
                if !proc.isRunning { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            lineBuffer.append(chunk)
            while let nlIndex = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<nlIndex)
                lineBuffer.removeSubrange(lineBuffer.startIndex...nlIndex)
                if let line = String(data: lineData, encoding: .utf8) {
                    ingestOutputLine(jobId: jobId, line: line)
                }
            }
        }
        if !lineBuffer.isEmpty, let tail = String(data: lineBuffer, encoding: .utf8) {
            ingestOutputLine(jobId: jobId, line: tail)
        }

        proc.waitUntilExit()
        activeProcesses.removeValue(forKey: jobId)

        guard var job = jobs[jobId] else { return }
        if cancelledJobIds.contains(jobId) {
            job.state = .cancelled
        } else if proc.terminationStatus == 0 {
            job.state = .completed
        } else {
            job.state = .failed
            job.errorMessage = job.recentLogs.last ?? "mlx_lm.lora exited with code \(proc.terminationStatus)"
        }
        job.finishedAt = Date()
        jobs[jobId] = job
    }

    private func ingestOutputLine(jobId: String, line: String) {
        let safeLine = SecretRedactor.redact(line.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: 400)
        guard !safeLine.isEmpty, var job = jobs[jobId] else { return }

        job.recentLogs.append(safeLine)
        if job.recentLogs.count > Self.maxRecentLogLines {
            job.recentLogs.removeFirst(job.recentLogs.count - Self.maxRecentLogLines)
        }
        if let point = LoRALogMetricParser.parseLine(safeLine) {
            job.metrics.append(point)
        }
        jobs[jobId] = job
    }

    private func updateJobFailure(jobId: String, message: String) {
        guard var job = jobs[jobId] else { return }
        job.state = .failed
        job.errorMessage = SecretRedactor.redact(message, maxLength: 400)
        job.finishedAt = Date()
        jobs[jobId] = job
    }
}
