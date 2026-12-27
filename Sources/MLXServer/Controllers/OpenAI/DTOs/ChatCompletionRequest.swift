import Foundation
import MLXInference

public struct OpenAIToolCallFunction: Codable, Sendable, Equatable {
    public let name: String
    public let arguments: String

    public init(name: String, arguments: String) {
        self.name = name
        self.arguments = arguments
    }
}

public struct OpenAIToolCall: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let function: OpenAIToolCallFunction

    public init(id: String, type: String = "function", function: OpenAIToolCallFunction) {
        self.id = id
        self.type = type
        self.function = function
    }
}

public struct OpenAIToolFunctionDefinition: Codable, Sendable, Equatable {
    public let name: String
    public let description: String?
    public let parameters: JSONValue?

    public init(name: String, description: String? = nil, parameters: JSONValue? = nil) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct OpenAIToolDefinition: Codable, Sendable, Equatable {
    public let type: String
    public let function: OpenAIToolFunctionDefinition

    public init(type: String = "function", function: OpenAIToolFunctionDefinition) {
        self.type = type
        self.function = function
    }

    public func toCanonical() -> CanonicalToolDefinition {
        CanonicalToolDefinition(
            type: type,
            function: CanonicalToolFunction(
                name: function.name,
                description: function.description,
                parameters: function.parameters
            )
        )
    }
}

public enum OpenAIToolChoice: Codable, Sendable, Equatable {
    case auto
    case none
    case required
    case function(name: String)

    private struct ObjectChoice: Codable {
        struct FunctionName: Codable {
            let name: String
        }
        let type: String
        let function: FunctionName?
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            switch str.lowercased() {
            case "none":
                self = .none
            case "required":
                self = .required
            default:
                self = .auto
            }
            return
        }
        if let obj = try? container.decode(ObjectChoice.self), let fnName = obj.function?.name {
            self = .function(name: fnName)
            return
        }
        self = .auto
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .auto:
            try container.encode("auto")
        case .none:
            try container.encode("none")
        case .required:
            try container.encode("required")
        case .function(let name):
            try container.encode(ObjectChoice(type: "function", function: .init(name: name)))
        }
    }

    public func toCanonical() -> CanonicalToolChoice {
        switch self {
        case .auto: return .auto
        case .none: return .none
        case .required: return .required
        case .function(let name): return .specific(name: name)
        }
    }
}

public struct OpenAIImageURLPayload: Codable, Sendable, Equatable {
    public let url: String
    public let detail: String?

    public init(url: String, detail: String? = nil) {
        self.url = url
        self.detail = detail
    }
}

public struct OpenAIJSONSchemaSpec: Codable, Sendable, Equatable {
    public let name: String?
    public let schema: JSONValue?
    public let strict: Bool?

    public init(name: String? = nil, schema: JSONValue? = nil, strict: Bool? = nil) {
        self.name = name
        self.schema = schema
        self.strict = strict
    }
}

public struct OpenAIResponseFormat: Codable, Sendable, Equatable {
    public let type: String
    public let jsonSchema: OpenAIJSONSchemaSpec?

    enum CodingKeys: String, CodingKey {
        case type
        case jsonSchema = "json_schema"
    }

    public init(type: String, jsonSchema: OpenAIJSONSchemaSpec? = nil) {
        self.type = type
        self.jsonSchema = jsonSchema
    }
}

public struct ChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String?
    public let name: String?
    public let toolCallId: String?
    public let toolCalls: [OpenAIToolCall]?
    public let reasoningContent: String?
    public let images: [ImageAttachment]?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case name
        case toolCallId = "tool_call_id"
        case toolCalls = "tool_calls"
        case reasoningContent = "reasoning_content"
    }

    private struct ContentPart: Decodable {
        let type: String?
        let text: String?
        let imageUrl: OpenAIImageURLPayload?

        enum CodingKeys: String, CodingKey {
            case type
            case text
            case imageUrl = "image_url"
        }
    }

    public init(
        role: String,
        content: String?,
        name: String? = nil,
        toolCallId: String? = nil,
        toolCalls: [OpenAIToolCall]? = nil,
        reasoningContent: String? = nil,
        images: [ImageAttachment]? = nil
    ) {
        self.role = role
        self.content = content
        self.name = name
        self.toolCallId = toolCallId
        self.toolCalls = toolCalls
        self.reasoningContent = reasoningContent
        self.images = images
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(String.self, forKey: .role)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.toolCallId = try container.decodeIfPresent(String.self, forKey: .toolCallId)
        self.toolCalls = try container.decodeIfPresent([OpenAIToolCall].self, forKey: .toolCalls)
        self.reasoningContent = try container.decodeIfPresent(String.self, forKey: .reasoningContent)

        if let str = try? container.decodeIfPresent(String.self, forKey: .content) {
            self.content = str
            self.images = nil
        } else if let parts = try? container.decodeIfPresent([ContentPart].self, forKey: .content) {
            let texts = parts.compactMap(\.text)
            self.content = texts.isEmpty ? nil : texts.joined(separator: "\n")
            var decodedImages: [ImageAttachment] = []
            for part in parts where part.type == "image_url" {
                guard let urlString = part.imageUrl?.url else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .content,
                        in: container,
                        debugDescription: "Missing image_url.url in content part"
                    )
                }
                do {
                    decodedImages.append(try ImageAttachment.validated(dataURLOrBase64: urlString))
                } catch {
                    throw DecodingError.dataCorruptedError(
                        forKey: .content,
                        in: container,
                        debugDescription: error.localizedDescription
                    )
                }
            }
            self.images = decodedImages.isEmpty ? nil : decodedImages
        } else {
            self.content = nil
            self.images = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(reasoningContent, forKey: .reasoningContent)
    }

    public func toCanonical() -> CanonicalChatMessage {
        CanonicalChatMessage(
            role: role,
            content: content,
            name: name,
            toolCallId: toolCallId,
            toolCalls: toolCalls?.map { call in
                CanonicalToolCall(
                    id: call.id,
                    name: call.function.name,
                    argumentsJSON: call.function.arguments
                )
            },
            images: images
        )
    }
}

public struct ChatCompletionRequest: Codable, Sendable {
    public let model: String
    public let messages: [ChatMessage]
    public let temperature: Float?
    public let topP: Float?
    public let maxTokens: Int?
    public let stream: Bool?
    public let stop: [String]?
    public let tools: [OpenAIToolDefinition]?
    public let toolChoice: OpenAIToolChoice?
    public let parallelToolCalls: Bool?
    public let responseFormat: OpenAIResponseFormat?
    public let seed: UInt64?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case topP = "top_p"
        case maxTokens = "max_tokens"
        case stream
        case stop
        case tools
        case toolChoice = "tool_choice"
        case parallelToolCalls = "parallel_tool_calls"
        case responseFormat = "response_format"
        case seed
    }

    public init(
        model: String,
        messages: [ChatMessage],
        temperature: Float? = nil,
        topP: Float? = nil,
        maxTokens: Int? = nil,
        stream: Bool? = nil,
        stop: [String]? = nil,
        tools: [OpenAIToolDefinition]? = nil,
        toolChoice: OpenAIToolChoice? = nil,
        parallelToolCalls: Bool? = nil,
        responseFormat: OpenAIResponseFormat? = nil,
        seed: UInt64? = nil
    ) {
        self.model = model
        self.messages = messages
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.stream = stream
        self.stop = stop
        self.tools = tools
        self.toolChoice = toolChoice
        self.parallelToolCalls = parallelToolCalls
        self.responseFormat = responseFormat
        self.seed = seed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.model = try container.decode(String.self, forKey: .model)
        self.messages = try container.decode([ChatMessage].self, forKey: .messages)
        self.temperature = try container.decodeIfPresent(Float.self, forKey: .temperature)
        self.topP = try container.decodeIfPresent(Float.self, forKey: .topP)
        self.maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens)
        self.stream = try container.decodeIfPresent(Bool.self, forKey: .stream)
        self.tools = try container.decodeIfPresent([OpenAIToolDefinition].self, forKey: .tools)
        self.toolChoice = try container.decodeIfPresent(OpenAIToolChoice.self, forKey: .toolChoice)
        self.parallelToolCalls = try container.decodeIfPresent(Bool.self, forKey: .parallelToolCalls)
        self.responseFormat = try container.decodeIfPresent(OpenAIResponseFormat.self, forKey: .responseFormat)
        self.seed = try container.decodeIfPresent(UInt64.self, forKey: .seed)
        if let stopArray = try? container.decode([String].self, forKey: .stop) {
            self.stop = stopArray
        } else if let singleStop = try? container.decode(String.self, forKey: .stop) {
            self.stop = [singleStop]
        } else {
            self.stop = nil
        }
    }
}

public struct LegacyCompletionRequest: Codable, Sendable {
    public let model: String
    public let prompt: String
    public let suffix: String?
    public let temperature: Float?
    public let topP: Float?
    public let maxTokens: Int?
    public let stream: Bool?
    public let stop: [String]?
    public let seed: UInt64?

    enum CodingKeys: String, CodingKey {
        case model
        case prompt
        case suffix
        case temperature
        case topP = "top_p"
        case maxTokens = "max_tokens"
        case stream
        case stop
        case seed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.model = try container.decode(String.self, forKey: .model)
        if let str = try? container.decode(String.self, forKey: .prompt) {
            self.prompt = str
        } else if let arr = try? container.decode([String].self, forKey: .prompt) {
            self.prompt = arr.joined(separator: "\n")
        } else {
            self.prompt = ""
        }
        self.suffix = try container.decodeIfPresent(String.self, forKey: .suffix)
        self.temperature = try container.decodeIfPresent(Float.self, forKey: .temperature)
        self.topP = try container.decodeIfPresent(Float.self, forKey: .topP)
        self.maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens)
        self.stream = try container.decodeIfPresent(Bool.self, forKey: .stream)
        self.seed = try container.decodeIfPresent(UInt64.self, forKey: .seed)
        if let stopArray = try? container.decode([String].self, forKey: .stop) {
            self.stop = stopArray
        } else if let singleStop = try? container.decode(String.self, forKey: .stop) {
            self.stop = [singleStop]
        } else {
            self.stop = nil
        }
    }
}

public struct LegacyCompletionResponse: Codable, Sendable {
    public struct Choice: Codable, Sendable {
        public let text: String
        public let index: Int
        public let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case text
            case index
            case finishReason = "finish_reason"
        }
    }

    public let id: String
    public let object: String
    public let created: Int
    public let model: String
    public let choices: [Choice]
    public let usage: ChatCompletionResponse.Usage

    public init(
        id: String = "cmpl-\(UUID().uuidString.prefix(12))",
        object: String = "text_completion",
        created: Int = Int(Date().timeIntervalSince1970),
        model: String,
        choices: [Choice],
        usage: ChatCompletionResponse.Usage
    ) {
        self.id = id
        self.object = object
        self.created = created
        self.model = model
        self.choices = choices
        self.usage = usage
    }
}

public struct LegacyCompletionChunk: Codable, Sendable {
    public struct Choice: Codable, Sendable {
        public let text: String
        public let index: Int
        public let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case text
            case index
            case finishReason = "finish_reason"
        }
    }

    public let id: String
    public let object: String
    public let created: Int
    public let model: String
    public let choices: [Choice]

    public init(
        id: String,
        object: String = "text_completion",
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
