import Foundation
import MLXCore
import MLXInference

public struct ResolvedModel: Sendable, Equatable {
    public let targetModelId: String
    public let preferredEngine: EngineType
    public let contextLength: Int?
    public let matchedAlias: String?
    public let usedFallback: Bool
    public let fallbackReason: String?
    public let profileOverride: RoutingProfileOverride?

    public init(
        targetModelId: String,
        preferredEngine: EngineType = .nativeSwift,
        contextLength: Int? = nil,
        matchedAlias: String? = nil,
        usedFallback: Bool = false,
        fallbackReason: String? = nil,
        profileOverride: RoutingProfileOverride? = nil
    ) {
        self.targetModelId = targetModelId
        self.preferredEngine = preferredEngine
        self.contextLength = contextLength
        self.matchedAlias = matchedAlias
        self.usedFallback = usedFallback
        self.fallbackReason = fallbackReason
        self.profileOverride = profileOverride
    }
}

public actor ModelResolver {
    private let volumeRepository: VolumeRepository
    private let modelRouter: ModelRouter?

    public init(
        volumeRepository: VolumeRepository,
        modelRouter: ModelRouter? = nil
    ) {
        self.volumeRepository = volumeRepository
        self.modelRouter = modelRouter
    }

    public func resolve(modelName: String) async throws -> ResolvedModel {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        let routing: ModelRoutingResolution
        if let modelRouter {
            routing = await modelRouter.resolve(modelName: trimmed)
        } else {
            routing = ModelRoutingResolution(requestedName: trimmed, targetModelId: trimmed)
        }

        let target = routing.targetModelId
        let overrideContext = routing.profileOverride?.contextLength

        // Exact match against registered physical models
        if let registered = try await volumeRepository.getModel(id: target) {
            let engine = ModelCompatibilityDetector.detectFromModelId(registered.id).recommendedEngine
            return ResolvedModel(
                targetModelId: registered.id,
                preferredEngine: engine,
                contextLength: overrideContext ?? registered.contextLength,
                matchedAlias: routing.matchedAlias,
                usedFallback: routing.usedFallback,
                fallbackReason: routing.fallbackReason,
                profileOverride: routing.profileOverride
            )
        }

        // Case-insensitive exact, suffix, or substring match against registered models
        let allModels = try await volumeRepository.getAllModels()
        let lowerTarget = target.lowercased()
        if !lowerTarget.isEmpty,
           let matching = allModels.first(where: { model in
               let lowerId = model.id.lowercased()
               return lowerId == lowerTarget ||
                   lowerId.hasSuffix("/" + lowerTarget) ||
                   lowerId.contains(lowerTarget)
           }) {
            let engine = ModelCompatibilityDetector.detectFromModelId(matching.id).recommendedEngine
            return ResolvedModel(
                targetModelId: matching.id,
                preferredEngine: engine,
                contextLength: overrideContext ?? matching.contextLength,
                matchedAlias: routing.matchedAlias,
                usedFallback: routing.usedFallback,
                fallbackReason: routing.fallbackReason,
                profileOverride: routing.profileOverride
            )
        }

        // Direct fallback with requested/routed model identifier
        let fallbackEngine = ModelCompatibilityDetector.detectFromModelId(target).recommendedEngine
        return ResolvedModel(
            targetModelId: target,
            preferredEngine: fallbackEngine,
            contextLength: overrideContext,
            matchedAlias: routing.matchedAlias,
            usedFallback: routing.usedFallback,
            fallbackReason: routing.fallbackReason,
            profileOverride: routing.profileOverride
        )
    }
}
