import Foundation
import MLXCore

public enum AudioEngineError: Error, LocalizedError, Sendable, Equatable {
    case mlxAudioNotInstalled(instructions: String)
    case invalidInput(String)
    case processingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .mlxAudioNotInstalled(let instructions):
            return instructions
        case .invalidInput(let message):
            return message
        case .processingFailed(let message):
            return message
        }
    }
}

public struct AudioTranscriptionResult: Codable, Sendable, Equatable {
    public let text: String
    public let language: String?
    public let durationSeconds: Double?

    public init(text: String, language: String? = nil, durationSeconds: Double? = nil) {
        self.text = text
        self.language = language
        self.durationSeconds = durationSeconds
    }
}

public struct AudioSpeechResult: Sendable, Equatable {
    public let audioData: Data
    public let contentType: String

    public init(audioData: Data, contentType: String = "audio/wav") {
        self.audioData = audioData
        self.contentType = contentType
    }
}

public protocol AudioEngine: Sendable {
    func isMLXAudioAvailable() async -> Bool
    func transcribe(
        audioData: Data,
        filename: String,
        model: String,
        language: String?,
        responseFormat: String
    ) async throws -> AudioTranscriptionResult
    func synthesizeSpeech(
        model: String,
        input: String,
        voice: String,
        responseFormat: String,
        speed: Double
    ) async throws -> AudioSpeechResult
}

public actor PythonAudioEngine: AudioEngine {
    public static let installInstructions = "Optional package 'mlx-audio' is not installed in the managed Python environment. Open Settings -> Python Runtime, enable 'Include mlx-audio (STT/TTS)', and click Install or Upgrade."
    public static let maxUploadBytes = 25 * 1024 * 1024 // 25 MB

    private let venvDirectory: URL
    private let tempBaseDirectory: URL

    public init(
        venvDirectory: URL = PythonVenvManager.defaultVenvDirectory(),
        tempBaseDirectory: URL = DatabaseManager.defaultDirectoryURL
    ) {
        self.venvDirectory = venvDirectory
        self.tempBaseDirectory = tempBaseDirectory
    }

    public func isMLXAudioAvailable() async -> Bool {
        let status = PythonVenvManager.inspectStatus(venvDirectory: venvDirectory)
        return status.mlxAudioVersion != nil
    }

    public func transcribe(
        audioData: Data,
        filename: String,
        model: String,
        language: String?,
        responseFormat: String
    ) async throws -> AudioTranscriptionResult {
        guard !audioData.isEmpty, audioData.count <= Self.maxUploadBytes else {
            throw AudioEngineError.invalidInput("Audio payload must be between 1 byte and 25 MB.")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AudioEngineError.invalidInput("Audio transcription model must not be empty.")
        }

        let status = PythonVenvManager.inspectStatus(venvDirectory: venvDirectory)
        guard status.exists, status.mlxAudioVersion != nil else {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: Self.installInstructions)
        }

        let safeDir = try prepareValidatedTempDir()
        let ext = sanitizedAudioExtension(from: filename)
        let inputFileName = "stt_\(UUID().uuidString).\(ext)"
        let inputURL = try StoragePoolManager.validateSafeRelativePath(inputFileName, within: safeDir)

        try audioData.write(to: inputURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
        defer { try? FileManager.default.removeItem(at: inputURL) }

        let script = """
        import json, sys
        try:
            from mlx_audio.stt.generate import generate_transcription
        except ImportError:
            print(json.dumps({"error": "mlx_audio_missing"}))
            sys.exit(2)
        audio_path = sys.argv[1]
        model_id = sys.argv[2]
        lang = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else None
        kwargs = {"model": model_id, "audio": audio_path}
        if lang:
            kwargs["language"] = lang
        result = generate_transcription(**kwargs)
        text = getattr(result, "text", None)
        if text is None and isinstance(result, dict):
            text = result.get("text", "")
        elif text is None:
            text = str(result)
        print(json.dumps({"text": text, "language": lang}))
        """

        let (exitCode, stdout, stderr) = try runPython(
            pythonURL: status.pythonURL,
            arguments: ["-c", script, inputURL.path, model, language ?? ""]
        )

        if exitCode == 2 || stdout.contains("mlx_audio_missing") {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: Self.installInstructions)
        }
        guard exitCode == 0,
              let jsonLine = stdout.split(whereSeparator: \.isNewline).last.map(String.init),
              let data = jsonLine.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AudioTranscriptionResult.self, from: data) else {
            throw AudioEngineError.processingFailed(SecretRedactor.redact(stderr.isEmpty ? stdout : stderr, maxLength: 400))
        }
        return decoded
    }

    public func synthesizeSpeech(
        model: String,
        input: String,
        voice: String,
        responseFormat: String,
        speed: Double
    ) async throws -> AudioSpeechResult {
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty, trimmedInput.count <= 4096 else {
            throw AudioEngineError.invalidInput("Speech input must be non-empty and at most 4096 characters.")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AudioEngineError.invalidInput("TTS model must not be empty.")
        }
        let clampedSpeed = max(0.25, min(4.0, speed))

        let status = PythonVenvManager.inspectStatus(venvDirectory: venvDirectory)
        guard status.exists, status.mlxAudioVersion != nil else {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: Self.installInstructions)
        }

        let safeDir = try prepareValidatedTempDir()
        let prefixName = "tts_\(UUID().uuidString)"
        let outPrefixURL = try StoragePoolManager.validateSafeRelativePath(prefixName, within: safeDir)
        let expectedWavURL = safeDir.appendingPathComponent("\(prefixName).wav")
        let altWavURL = safeDir.appendingPathComponent("\(prefixName)_000.wav")
        defer {
            try? FileManager.default.removeItem(at: expectedWavURL)
            try? FileManager.default.removeItem(at: altWavURL)
        }

        let script = """
        import sys
        try:
            from mlx_audio.tts.generate import generate_audio
        except ImportError:
            print("mlx_audio_missing")
            sys.exit(2)
        generate_audio(
            text=sys.argv[1],
            model=sys.argv[2],
            voice=sys.argv[3],
            speed=float(sys.argv[4]),
            file_prefix=sys.argv[5],
            audio_format="wav"
        )
        """

        let (exitCode, stdout, stderr) = try runPython(
            pythonURL: status.pythonURL,
            arguments: ["-c", script, trimmedInput, model, voice, String(clampedSpeed), outPrefixURL.path]
        )

        if exitCode == 2 || stdout.contains("mlx_audio_missing") {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: Self.installInstructions)
        }
        guard exitCode == 0 else {
            throw AudioEngineError.processingFailed(SecretRedactor.redact(stderr.isEmpty ? stdout : stderr, maxLength: 400))
        }

        let targetURL = FileManager.default.fileExists(atPath: expectedWavURL.path) ? expectedWavURL : altWavURL
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw AudioEngineError.processingFailed("TTS engine completed without generating an audio file.")
        }

        let data = try Data(contentsOf: targetURL)
        return AudioSpeechResult(audioData: data, contentType: Self.contentType(for: responseFormat))
    }

    public static func contentType(for responseFormat: String) -> String {
        switch responseFormat.lowercased() {
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "opus": return "audio/opus"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        default: return "application/octet-stream"
        }
    }

    private func prepareValidatedTempDir() throws -> URL {
        let dir = try StoragePoolManager.validateSafeRelativePath("audio_tmp", within: tempBaseDirectory)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        return dir
    }

    private func sanitizedAudioExtension(from filename: String) -> String {
        let raw = (filename as NSString).pathExtension.lowercased()
        let allowed: Set<String> = ["wav", "mp3", "m4a", "flac", "ogg", "webm", "mp4", "aac"]
        return allowed.contains(raw) ? raw : "wav"
    }

    private func runPython(pythonURL: URL, arguments: [String]) throws -> (Int32, String, String) {
        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, out, err)
    }
}

public actor MockAudioEngine: AudioEngine {
    public var available: Bool
    public var cannedTranscription: AudioTranscriptionResult
    public var cannedSpeech: AudioSpeechResult

    public init(
        available: Bool = true,
        cannedTranscription: AudioTranscriptionResult = AudioTranscriptionResult(
            text: "Hello from mock STT",
            language: "en",
            durationSeconds: 1.5
        ),
        cannedSpeech: AudioSpeechResult = AudioSpeechResult(
            audioData: Data("RIFFmockWAVEfmt ".utf8),
            contentType: "audio/wav"
        )
    ) {
        self.available = available
        self.cannedTranscription = cannedTranscription
        self.cannedSpeech = cannedSpeech
    }

    public func isMLXAudioAvailable() async -> Bool {
        available
    }

    public func transcribe(
        audioData: Data,
        filename: String,
        model: String,
        language: String?,
        responseFormat: String
    ) async throws -> AudioTranscriptionResult {
        guard available else {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: PythonAudioEngine.installInstructions)
        }
        guard !audioData.isEmpty else {
            throw AudioEngineError.invalidInput("Audio payload must not be empty.")
        }
        return AudioTranscriptionResult(
            text: cannedTranscription.text,
            language: language ?? cannedTranscription.language,
            durationSeconds: cannedTranscription.durationSeconds
        )
    }

    public func synthesizeSpeech(
        model: String,
        input: String,
        voice: String,
        responseFormat: String,
        speed: Double
    ) async throws -> AudioSpeechResult {
        guard available else {
            throw AudioEngineError.mlxAudioNotInstalled(instructions: PythonAudioEngine.installInstructions)
        }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AudioEngineError.invalidInput("Speech input must not be empty.")
        }
        return AudioSpeechResult(
            audioData: cannedSpeech.audioData,
            contentType: PythonAudioEngine.contentType(for: responseFormat)
        )
    }
}
