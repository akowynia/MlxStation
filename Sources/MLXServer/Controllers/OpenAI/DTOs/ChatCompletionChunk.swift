import Foundation

public struct OpenAIStreamToolCallFunctionDelta: Codable, Sendable {
    public let name: String?
    public let arguments: String?

    public init(name: String? = nil, arguments: String? = nil) {
        self.name = name
        self.arguments = arguments
    }
}

public struct OpenAIStreamToolCallDelta: Codable, Sendable {
    public let index: Int
    public let id: String?
    public let type: String?
    public let function: OpenAIStreamToolCallFunctionDelta?

    public init(
        index: Int,
        id: String? = nil,
        type: String? = "function",
        function: OpenAIStreamToolCallFunctionDelta? = nil
    ) {
        self.index = index
        self.id = id
        self.type = type
        self.function = function
    }
}

public struct ChatCompletionChunk: Codable, Sendable {
    public struct Delta: Codable, Sendable {
        public let role: String?
        public let content: String?
        public let reasoningContent: String?
        public let toolCalls: [OpenAIStreamToolCallDelta]?

        enum CodingKeys: String, CodingKey {
            case role
            case content
            case reasoningContent = "reasoning_content"
            case toolCalls = "tool_calls"
        }

        public init(
            role: String? = nil,
            content: String? = nil,
            reasoningContent: String? = nil,
            toolCalls: [OpenAIStreamToolCallDelta]? = nil
        ) {
            self.role = role
            self.content = content
            self.reasoningContent = reasoningContent
            self.toolCalls = toolCalls
        }
    }

    public struct Choice: Codable, Sendable {
        public let index: Int
        public let delta: Delta
        public let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index
            case delta
            case finishReason = "finish_reason"
        }

        public init(index: Int, delta: Delta, finishReason: String? = nil) {
            self.index = index
            self.delta = delta
            self.finishReason = finishReason
        }
    }

    public let id: String
    public let object: String
    public let created: Int
    public let model: String
    public let choices: [Choice]

    public init(
        id: String,
        object: String = "chat.completion.chunk",
        created: Int = Int(Date().timeIntervalSince1970),
        model: String,
        choices: [Choice]
    ) {
        self.id = id
        self.object = object
        self.created = created
        self.model = model
        self.choices = choices
    }
}
