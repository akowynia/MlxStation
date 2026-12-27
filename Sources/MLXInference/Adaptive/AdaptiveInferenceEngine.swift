import Foundation
import MLXCore

private final class EngineTypeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: EngineType

    init(_ value: EngineType) {
        self._value = value
    }

    var value: EngineType {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _value = newValue
        }
    }
}

public actor AdaptiveInferenceEngine: InferenceEngine {
    private let engineTypeBox: EngineTypeBox
    private var activeEngine: (any InferenceEngine)?
    private var customPythonURL: URL?
    private let runnerScriptURL: URL?
    private var diskKVCacheManager: DiskKVCacheManager?
    private var clusterConfig: ClusterConfig?

    public init(
        customPythonURL: URL? = nil,
        runnerScriptURL: URL? = nil,
        diskKVCacheManager: DiskKVCacheManager? = nil
    ) {
        self.customPythonURL = customPythonURL
        self.runnerScriptURL = runnerScriptURL
        self.diskKVCacheManager = diskKVCacheManager
        self.engineTypeBox = EngineTypeBox(.nativeSwift)
    }

    public func setDiskKVCacheManager(_ manager: DiskKVCacheManager?) {
        self.diskKVCacheManager = manager
    }

    public func setClusterConfig(_ config: ClusterConfig?) async {
        self.clusterConfig = config
        if let py = activeEngine as? PythonMLXEngine {
            await py.setClusterConfig(config)
        }
    }

    /// Returns true when strict grammar mode is requested for a schema containing constructs
    /// unsupported by the native Swift FSM (so routing to Python outlines/xgrammar is preferred).
    public static func shouldPreferPythonForStructuredDecoding(parameters: GenerationParameters) -> Bool {
        guard parameters.responseFormatType == "json_schema" else { return false }
        guard parameters.structuredDecodingMode == "strict_grammar" else { return false }
        return !JSONSchemaSupportChecker.isNativelySupported(schemaJSON: parameters.responseJsonSchema)
    }

    public nonisolated var engineType: EngineType {
        engineTypeBox.value
    }

    public func setCustomPythonURL(_ url: URL?) {
        self.customPythonURL = url
    }

    public var status: EngineStatus {
        get async {
            if let active = activeEngine {
                return await active.status
            }
            return .idle
        }
    }

    public func getActiveEngine() -> (any InferenceEngine)? {
        activeEngine
    }

    public func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws {
        // Ensure any previously loaded model/subprocess is unloaded before loading the next one
        if let previous = activeEngine {
            try? await previous.unloadModel()
            self.activeEngine = nil
        }

        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: localURL)
        let targetEngine: EngineType
        if configuration.draftModelURL != nil || (configuration.adapterPath?.isEmpty == false) {
            targetEngine = .pythonMLX
        } else if let explicit = configuration.preferredEngine {
            targetEngine = explicit
        } else {
            targetEngine = compatibility.recommendedEngine
        }

        if targetEngine == .pythonMLX {
            let pyEngine = PythonMLXEngine(
                customPythonURL: customPythonURL,
                runnerScriptURL: runnerScriptURL
            )
            await pyEngine.setClusterConfig(clusterConfig)
            self.activeEngine = pyEngine
            self.engineTypeBox.value = .pythonMLX
            try await pyEngine.loadModel(from: localURL, configuration: configuration)
        } else {
            let swiftEngine = MLXSwiftEngine(diskKVCacheManager: diskKVCacheManager)
            self.activeEngine = swiftEngine
            self.engineTypeBox.value = .nativeSwift
            do {
                try await swiftEngine.loadModel(from: localURL, configuration: configuration)
            } catch {
                let errDesc = error.localizedDescription
                let isUnsupported = errDesc.contains("Unsupported model type") || errDesc.contains("unsupportedModelType")
                if isUnsupported {
                    try? await swiftEngine.unloadModel()
                    let pyEngine = PythonMLXEngine(
                        customPythonURL: customPythonURL,
                        runnerScriptURL: runnerScriptURL
                    )
                    await pyEngine.setClusterConfig(clusterConfig)
                    self.activeEngine = pyEngine
                    self.engineTypeBox.value = .pythonMLX
                    try await pyEngine.loadModel(from: localURL, configuration: configuration)
                } else {
                    throw error
                }
            }
        }
    }

    public func unloadModel() async throws {
        if let active = activeEngine {
            try await active.unloadModel()
        }
        self.activeEngine = nil
    }

    public func abortGeneration() async {
        if let active = activeEngine {
            await active.abortGeneration()
        }
    }

    public func clearCache() async {
        if let active = activeEngine {
            await active.clearCache()
        }
    }

    public nonisolated func generate(
        prompt: String,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: messages, tools: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        AsyncThrowingStream { continuation in
            Task {
                guard let engine = await self.getActiveEngine() else {
                    continuation.finish(throwing: MLXStationError.engineError("No model loaded in inference engine"))
                    return
                }

                do {
                    for try await token in engine.generate(
                        prompt: prompt,
                        messages: messages,
                        tools: tools,
                        parameters: parameters
                    ) {
                        continuation.yield(token)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

