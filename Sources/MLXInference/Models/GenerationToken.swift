import Foundation

public struct GenerationToken: Sendable, Codable, Equatable {
    public let text: String
    public let tokenIndex: Int
    public let isFirstToken: Bool
    public let ttftMs: Double?
    public let tps: Double?
    public let isFinished: Bool
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let promptEvalTps: Double?
    public let generationTps: Double?
    public let peakMemoryBytes: Int64?
    public let cachedPromptTokens: Int?
    public let cacheCreationInputTokens: Int?
    public let cacheReadInputTokens: Int?
    public let fromDraft: Bool?
    public let acceptedDraftTokens: Int?
    public let totalDraftTokens: Int?

    public init(
        text: String,
        tokenIndex: Int,
        isFirstToken: Bool = false,
        ttftMs: Double? = nil,
        tps: Double? = nil,
        isFinished: Bool = false,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        promptEvalTps: Double? = nil,
        generationTps: Double? = nil,
        peakMemoryBytes: Int64? = nil,
        cachedPromptTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil,
        fromDraft: Bool? = nil,
        acceptedDraftTokens: Int? = nil,
        totalDraftTokens: Int? = nil
    ) {
        self.text = text
        self.tokenIndex = tokenIndex
        self.isFirstToken = isFirstToken
        self.ttftMs = ttftMs
        self.tps = tps
        self.isFinished = isFinished
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.promptEvalTps = promptEvalTps
        self.generationTps = generationTps
        self.peakMemoryBytes = peakMemoryBytes
        self.cachedPromptTokens = cachedPromptTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.fromDraft = fromDraft
        self.acceptedDraftTokens = acceptedDraftTokens
        self.totalDraftTokens = totalDraftTokens
    }
}
