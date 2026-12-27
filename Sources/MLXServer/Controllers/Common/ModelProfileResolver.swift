import Foundation
import MLXCore
import MLXInference

public enum ModelProfileResolver {
    public static func loadModelConfiguration(
        targetModelId: String,
        routeContextLength: Int?,
        profileRepository: ModelProfileRepository?,
        storagePoolManager: StoragePoolManager
    ) async -> ModelConfiguration {
        let profile = await fetchProfile(for: targetModelId, repository: profileRepository)
        var draftURL: URL?
        if let draftId = profile?.draftModelId, !draftId.isEmpty {
            draftURL = try? await storagePoolManager.resolveModelPath(modelId: draftId)
        }

        return ModelConfiguration(
            modelId: targetModelId,
            contextLength: profile?.contextLength ?? routeContextLength,
            quantization: nil,
            draftModelURL: draftURL,
            draftModelId: profile?.draftModelId,
            warmupOnLoad: profile?.warmupOnLoad ?? true,
            wiredMemoryLimitEnabled: profile?.wiredMemoryLimitEnabled ?? true,
            promptCachingEnabled: profile?.promptCachingEnabled ?? true,
            preferredEngine: profile.flatMap { option -> EngineType? in
                switch option.preferredEngineOption {
                case .auto: return nil
                case .nativeSwift: return .nativeSwift
                case .pythonMLX: return .pythonMLX
                }
            },
            adapterPath: profile?.adapterPath
        )
    }

    public static func resolveParameters(
        targetModelId: String,
        profileRepository: ModelProfileRepository?,
        routeContextLength: Int?,
        temperature: Float? = nil,
        topP: Float? = nil,
        topK: Int? = nil,
        minP: Float? = nil,
        maxTokens: Int? = nil,
        stopSequences: [String]? = nil,
        repetitionPenalty: Float? = nil,
        seed: UInt64? = nil
    ) async -> (parameters: GenerationParameters, systemPrompt: String?) {
        let profile = await fetchProfile(for: targetModelId, repository: profileRepository)

        var params = profile.map {
            GenerationParameters(profile: $0, fallbackContextLength: routeContextLength)
        } ?? GenerationParameters(maxTokens: 1024, maxKVSize: routeContextLength)

        if let temperature { params.temperature = temperature }
        if let topP { params.topP = topP }
        if let topK { params.topK = topK }
        if let minP { params.minP = minP }
        if let maxTokens { params.maxTokens = maxTokens }
        if let stopSequences, !stopSequences.isEmpty { params.stopSequences = stopSequences }
        if let repetitionPenalty { params.repetitionPenalty = repetitionPenalty }
        if let seed { params.seed = seed }

        let sysPrompt = profile?.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSystem = (sysPrompt?.isEmpty == false) ? sysPrompt : nil
        return (params.sanitized(), effectiveSystem)
    }

    public static func injectSystemPromptIfNeeded(
        messages: [CanonicalChatMessage],
        defaultSystemPrompt: String?
    ) -> [CanonicalChatMessage] {
        guard let sys = defaultSystemPrompt, !sys.isEmpty else { return messages }
        if messages.contains(where: { $0.role == "system" }) {
            return messages
        }
        return [CanonicalChatMessage(role: "system", content: sys)] + messages
    }

    private static func fetchProfile(
        for modelId: String,
        repository: ModelProfileRepository?
    ) async -> ModelProfileRecord? {
        guard let repository else { return nil }
        return try? await repository.getProfile(forModelId: modelId)
    }
}
