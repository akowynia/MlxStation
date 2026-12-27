import Foundation
import AppIntents
import MLXCore
import MLXInference

/// Shared headless runtime bridge allowing App Intents to communicate directly
/// with `MLXDaemon` without forcing the main GUI window to open.
public actor MLXStationIntentRuntime {
    public static let shared = MLXStationIntentRuntime()

    private var daemon: MLXDaemon?
    private var engine: (any InferenceEngine)?

    public func register(daemon: MLXDaemon, engine: any InferenceEngine) {
        self.daemon = daemon
        self.engine = engine
    }

    public func resolve() async throws -> (daemon: MLXDaemon, engine: any InferenceEngine) {
        if let daemon, let engine {
            return (daemon, engine)
        }
        let createdDaemon = try await MLXDaemon(inMemoryDatabase: false)
        let createdEngine = InferenceEngineFactory.createAdaptiveEngine()
        self.daemon = createdDaemon
        self.engine = createdEngine
        return (createdDaemon, createdEngine)
    }
}

public struct AskLocalModelIntent: AppIntent {
    public static let title: LocalizedStringResource = "Ask Local Model"
    public static let description = IntentDescription("Send a prompt to the active local MLX model without opening the main window.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Prompt")
    public var prompt: String

    @Parameter(title: "Model ID (Optional)")
    public var modelId: String?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (daemon, engine) = try await MLXStationIntentRuntime.shared.resolve()

        if let requested = modelId?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            let modelURL = try await daemon.storagePoolManager.resolveModelPath(modelId: requested)
            await daemon.lifecycleManager.beginLoading(modelId: requested)
            try await engine.loadModel(from: modelURL, configuration: ModelConfiguration(modelId: requested))
            await daemon.lifecycleManager.finishLoading(modelId: requested)
        }

        guard await daemon.lifecycleManager.currentModelId != nil else {
            return .result(value: "No model is currently loaded. Specify a model ID or load one in MLXStation.")
        }

        let message = IPCMessage(role: "user", content: prompt)
        let params = GenerationParameters(temperature: 0.7, topP: 0.9, maxTokens: 512)
        var output = ""
        for try await token in engine.generate(prompt: prompt, messages: [message], parameters: params) {
            output += token.text
        }
        return .result(value: output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public struct DescribeImageIntent: AppIntent {
    public static let title: LocalizedStringResource = "Describe Image"
    public static let description = IntentDescription("Analyze an image with the active local MLX vision model.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Image")
    public var image: IntentFile

    @Parameter(title: "Prompt (Optional)")
    public var prompt: String?

    @Parameter(title: "Model ID (Optional)")
    public var modelId: String?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (daemon, engine) = try await MLXStationIntentRuntime.shared.resolve()

        if let requested = modelId?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            let modelURL = try await daemon.storagePoolManager.resolveModelPath(modelId: requested)
            await daemon.lifecycleManager.beginLoading(modelId: requested)
            try await engine.loadModel(from: modelURL, configuration: ModelConfiguration(modelId: requested))
            await daemon.lifecycleManager.finishLoading(modelId: requested)
        }

        guard await daemon.lifecycleManager.currentModelId != nil else {
            return .result(value: "No vision model is currently loaded.")
        }

        let attachment = ImageAttachment(
            mimeType: "image/png",
            base64Data: image.data.base64EncodedString()
        )
        let effectivePrompt = (prompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? prompt!
            : "Describe this image in detail."
        let message = IPCMessage(role: "user", content: effectivePrompt, images: [attachment])
        let params = GenerationParameters(temperature: 0.4, topP: 0.9, maxTokens: 512)

        var output = ""
        for try await token in engine.generate(prompt: effectivePrompt, messages: [message], parameters: params) {
            output += token.text
        }
        return .result(value: output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public struct ListLoadedModelsIntent: AppIntent {
    public static let title: LocalizedStringResource = "List Loaded Models"
    public static let description = IntentDescription("Return the models currently loaded in MLXStation memory.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let (daemon, _) = try await MLXStationIntentRuntime.shared.resolve()
        if let active = await daemon.lifecycleManager.currentModelId {
            return .result(value: [active])
        }
        return .result(value: [])
    }
}

public struct UnloadModelsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Unload Models"
    public static let description = IntentDescription("Unload all active models from MLXStation unified memory.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (daemon, engine) = try await MLXStationIntentRuntime.shared.resolve()
        try? await engine.unloadModel()
        try? await daemon.lifecycleManager.evictCurrentModel()
        return .result(value: "Unloaded all active models.")
    }
}

public struct MLXStationShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskLocalModelIntent(),
            phrases: ["Ask local model in \(.applicationName)"],
            shortTitle: "Ask Local Model",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: ListLoadedModelsIntent(),
            phrases: ["List loaded models in \(.applicationName)"],
            shortTitle: "List Loaded Models",
            systemImageName: "memorychip"
        )
        AppShortcut(
            intent: UnloadModelsIntent(),
            phrases: ["Unload models in \(.applicationName)"],
            shortTitle: "Unload Models",
            systemImageName: "eject.fill"
        )
    }
}
