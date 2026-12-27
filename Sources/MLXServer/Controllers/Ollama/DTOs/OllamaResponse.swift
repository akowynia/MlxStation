import Foundation

public struct OllamaResponse: Codable, Sendable {
    public let model: String
    public let createdAt: String
    public let message: OllamaChatMessage?
    public let response: String?
    public let thinking: String?
    public let done: Bool
    public let totalDuration: Int64?
    public let loadDuration: Int64?
    public let promptEvalCount: Int?
    public let promptEvalDuration: Int64?
    public let evalCount: Int?
    public let evalDuration: Int64?

    enum CodingKeys: String, CodingKey {
        case model
        case createdAt = "created_at"
        case message
        case response
        case thinking
        case done
        case totalDuration = "total_duration"
        case loadDuration = "load_duration"
        case promptEvalCount = "prompt_eval_count"
        case promptEvalDuration = "prompt_eval_duration"
        case evalCount = "eval_count"
        case evalDuration = "eval_duration"
    }

    public init(
        model: String,
        createdAt: String = ISO8601DateFormatter().string(from: Date()),
        message: OllamaChatMessage? = nil,
        response: String? = nil,
        thinking: String? = nil,
        done: Bool = false,
        totalDuration: Int64? = nil,
        loadDuration: Int64? = nil,
        promptEvalCount: Int? = nil,
        promptEvalDuration: Int64? = nil,
        evalCount: Int? = nil,
        evalDuration: Int64? = nil
    ) {
        self.model = model
        self.createdAt = createdAt
        self.message = message
        self.response = response
        self.thinking = thinking
        self.done = done
        self.totalDuration = totalDuration
        self.loadDuration = loadDuration
        self.promptEvalCount = promptEvalCount
        self.promptEvalDuration = promptEvalDuration
        self.evalCount = evalCount
        self.evalDuration = evalDuration
    }
}
