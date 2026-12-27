import Foundation

public struct ModelConfiguration: Sendable, Codable, Equatable {
    public let modelId: String
    public let contextLength: Int?
    public let quantization: String?
    public let draftModelURL: URL?
    public let draftModelId: String?
    public let warmupOnLoad: Bool
    public let wiredMemoryLimitEnabled: Bool
    public let promptCachingEnabled: Bool
    public let preferredEngine: EngineType?
    public let adapterPath: String?
    public let extra: [String: String]

    public init(
        modelId: String,
        contextLength: Int? = nil,
        quantization: String? = nil,
        draftModelURL: URL? = nil,
        draftModelId: String? = nil,
        warmupOnLoad: Bool = true,
        wiredMemoryLimitEnabled: Bool = true,
        promptCachingEnabled: Bool = true,
        preferredEngine: EngineType? = nil,
        adapterPath: String? = nil,
        extra: [String: String] = [:]
    ) {
        self.modelId = modelId
        self.contextLength = contextLength
        self.quantization = quantization
        self.draftModelURL = draftModelURL
        self.draftModelId = draftModelId
        self.warmupOnLoad = warmupOnLoad
        self.wiredMemoryLimitEnabled = wiredMemoryLimitEnabled
        self.promptCachingEnabled = promptCachingEnabled
        self.preferredEngine = preferredEngine
        self.adapterPath = adapterPath
        self.extra = extra
    }
}
