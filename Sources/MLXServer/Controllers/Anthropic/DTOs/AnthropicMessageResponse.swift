import Foundation
import MLXInference

public struct AnthropicResponseContentBlock: Codable, Sendable, Equatable {
    public let type: String
    public let text: String?
    public let thinking: String?
    public let id: String?
    public let name: String?
    public let input: JSONValue?

    public init(type: String = "text", text: String) {
        self.type = type
        self.text = text
        self.thinking = nil
        self.id = nil
        self.name = nil
        self.input = nil
    }

    public init(thinking: String) {
        self.type = "thinking"
        self.text = nil
        self.thinking = thinking
        self.id = nil
        self.name = nil
        self.input = nil
    }

    public init(id: String, name: String, input: JSONValue) {
        self.type = "tool_use"
        self.text = nil
        self.thinking = nil
        self.id = id
        self.name = name
        self.input = input
    }
}

public struct AnthropicUsage: Codable, Sendable, Equatable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheCreationInputTokens: Int?
    public let cacheReadInputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
    }

    public init(
        inputTokens: Int,
        outputTokens: Int,
        cacheCreationInputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
    }
}

public struct AnthropicOutputUsage: Codable, Sendable, Equatable {
    public let outputTokens: Int

    enum CodingKeys: String, CodingKey {
        case outputTokens = "output_tokens"
    }

    public init(outputTokens: Int) {
        self.outputTokens = outputTokens
    }
}

public struct AnthropicMessageResponse: Codable, Sendable {
    public let id: String
    public let type: String
    public let role: String
    public let model: String
    public let content: [AnthropicResponseContentBlock]
    public let stopReason: String?
    public let stopSequence: String?
    public let usage: AnthropicUsage

    enum CodingKeys: String, CodingKey {
        case id, type, role, model, content
        case stopReason = "stop_reason"
        case stopSequence = "stop_sequence"
        case usage
    }

    public init(
        id: String,
        type: String = "message",
        role: String = "assistant",
        model: String,
        content: [AnthropicResponseContentBlock],
        stopReason: String? = "end_turn",
        stopSequence: String? = nil,
        usage: AnthropicUsage
    ) {
        self.id = id
        self.type = type
        self.role = role
        self.model = model
        self.content = content
        self.stopReason = stopReason
        self.stopSequence = stopSequence
        self.usage = usage
    }
}

// MARK: - Streaming SSE Events

public struct AnthropicEventMessageStart: Codable, Sendable {
    public let type: String
    public let message: AnthropicMessageResponse

    public init(message: AnthropicMessageResponse) {
        self.type = "message_start"
        self.message = message
    }
}

public struct AnthropicEventContentBlockStart: Codable, Sendable {
    public let type: String
    public let index: Int
    public let contentBlock: AnthropicResponseContentBlock

    enum CodingKeys: String, CodingKey {
        case type, index
        case contentBlock = "content_block"
    }

    public init(index: Int = 0, contentBlock: AnthropicResponseContentBlock = AnthropicResponseContentBlock(text: "")) {
        self.type = "content_block_start"
        self.index = index
        self.contentBlock = contentBlock
    }
}

public struct AnthropicTextDelta: Codable, Sendable {
    public let type: String
    public let text: String?
    public let thinking: String?
    public let partialJson: String?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case thinking
        case partialJson = "partial_json"
    }

    public init(type: String = "text_delta", text: String) {
        self.type = type
        self.text = text
        self.thinking = nil
        self.partialJson = nil
    }

    public init(thinking: String) {
        self.type = "thinking_delta"
        self.text = nil
        self.thinking = thinking
        self.partialJson = nil
    }

    public init(partialJson: String) {
        self.type = "input_json_delta"
        self.text = nil
        self.thinking = nil
        self.partialJson = partialJson
    }
}

public struct AnthropicEventContentBlockDelta: Codable, Sendable {
    public let type: String
    public let index: Int
    public let delta: AnthropicTextDelta

    public init(index: Int = 0, delta: AnthropicTextDelta) {
        self.type = "content_block_delta"
        self.index = index
        self.delta = delta
    }
}

public struct AnthropicEventContentBlockStop: Codable, Sendable {
    public let type: String
    public let index: Int

    public init(index: Int = 0) {
        self.type = "content_block_stop"
        self.index = index
    }
}

public struct AnthropicMessageDeltaBody: Codable, Sendable {
    public let stopReason: String?
    public let stopSequence: String?

    enum CodingKeys: String, CodingKey {
        case stopReason = "stop_reason"
        case stopSequence = "stop_sequence"
    }

    public init(stopReason: String? = "end_turn", stopSequence: String? = nil) {
        self.stopReason = stopReason
        self.stopSequence = stopSequence
    }
}

public struct AnthropicEventMessageDelta: Codable, Sendable {
    public let type: String
    public let delta: AnthropicMessageDeltaBody
    public let usage: AnthropicOutputUsage

    public init(delta: AnthropicMessageDeltaBody = AnthropicMessageDeltaBody(), usage: AnthropicOutputUsage) {
        self.type = "message_delta"
        self.delta = delta
        self.usage = usage
    }
}

public struct AnthropicEventMessageStop: Codable, Sendable {
    public let type: String

    public init() {
        self.type = "message_stop"
    }
}
