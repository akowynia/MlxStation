import Foundation
import MLXInference

public struct AnthropicCacheControl: Codable, Sendable, Equatable {
    public let type: String

    public init(type: String = "ephemeral") {
        self.type = type
    }

    public var isEphemeral: Bool {
        type.lowercased() == "ephemeral"
    }
}

public struct AnthropicTextBlock: Codable, Sendable, Equatable {
    public let type: String
    public let text: String
    public let cacheControl: AnthropicCacheControl?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case cacheControl = "cache_control"
    }

    public init(type: String = "text", text: String, cacheControl: AnthropicCacheControl? = nil) {
        self.type = type
        self.text = text
        self.cacheControl = cacheControl
    }
}

public enum AnthropicSystemPrompt: Codable, Sendable, Equatable {
    case text(String)
    case blocks([AnthropicTextBlock])

    public var stringValue: String {
        switch self {
        case .text(let str):
            return str
        case .blocks(let blocks):
            return blocks.map(\.text).joined(separator: "\n\n")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .text(str)
            return
        }
        if let blocks = try? container.decode([AnthropicTextBlock].self) {
            self = .blocks(blocks)
            return
        }
        throw DecodingError.typeMismatch(
            AnthropicSystemPrompt.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected String or [AnthropicTextBlock]")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let str):
            try container.encode(str)
        case .blocks(let blocks):
            try container.encode(blocks)
        }
    }
}

public enum AnthropicToolResultContent: Codable, Sendable, Equatable {
    case text(String)
    case blocks([AnthropicTextBlock])

    public var stringValue: String {
        switch self {
        case .text(let str):
            return str
        case .blocks(let blocks):
            return blocks.map(\.text).joined(separator: "\n")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .text(str)
            return
        }
        if let blocks = try? container.decode([AnthropicTextBlock].self) {
            self = .blocks(blocks)
            return
        }
        self = .text("")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let str):
            try container.encode(str)
        case .blocks(let blocks):
            try container.encode(blocks)
        }
    }
}

public struct AnthropicImageSource: Codable, Sendable, Equatable {
    public let type: String
    public let mediaType: String
    public let data: String

    enum CodingKeys: String, CodingKey {
        case type
        case mediaType = "media_type"
        case data
    }

    public init(type: String = "base64", mediaType: String, data: String) {
        self.type = type
        self.mediaType = mediaType
        self.data = data
    }
}

public enum AnthropicContentBlock: Codable, Sendable, Equatable {
    case text(String)
    case image(ImageAttachment)
    case toolUse(id: String, name: String, input: JSONValue)
    case toolResult(toolUseId: String, content: String, isError: Bool?)
    case other(type: String, rawJson: String)

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case source
        case id
        case name
        case input
        case toolUseId = "tool_use_id"
        case content
        case isError = "is_error"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text":
            let text = (try? container.decode(String.self, forKey: .text)) ?? ""
            self = .text(text)
        case "image":
            let src = try container.decode(AnthropicImageSource.self, forKey: .source)
            guard src.type.lowercased() == "base64" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .source,
                    in: container,
                    debugDescription: "Only base64 image sources are supported"
                )
            }
            do {
                let attachment = try ImageAttachment.validated(dataURLOrBase64: src.data, mimeTypeHint: src.mediaType)
                self = .image(attachment)
            } catch {
                throw DecodingError.dataCorruptedError(
                    forKey: .source,
                    in: container,
                    debugDescription: error.localizedDescription
                )
            }
        case "tool_use":
            let id = (try? container.decode(String.self, forKey: .id)) ?? ""
            let name = (try? container.decode(String.self, forKey: .name)) ?? ""
            let input = (try? container.decode(JSONValue.self, forKey: .input)) ?? .object([:])
            self = .toolUse(id: id, name: name, input: input)
        case "tool_result":
            let toolUseId = (try? container.decode(String.self, forKey: .toolUseId)) ?? ""
            let parsedContent = (try? container.decode(AnthropicToolResultContent.self, forKey: .content))?.stringValue ?? ""
            let isError = try? container.decodeIfPresent(Bool.self, forKey: .isError)
            self = .toolResult(toolUseId: toolUseId, content: parsedContent, isError: isError)
        default:
            let text = (try? container.decode(String.self, forKey: .text)) ?? ""
            self = .other(type: type, rawJson: text)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case .image(let attachment):
            try container.encode("image", forKey: .type)
            try container.encode(
                AnthropicImageSource(type: "base64", mediaType: attachment.mimeType, data: attachment.base64Data),
                forKey: .source
            )
        case .toolUse(let id, let name, let input):
            try container.encode("tool_use", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(input, forKey: .input)
        case .toolResult(let toolUseId, let content, let isError):
            try container.encode("tool_result", forKey: .type)
            try container.encode(toolUseId, forKey: .toolUseId)
            try container.encode(content, forKey: .content)
            try container.encodeIfPresent(isError, forKey: .isError)
        case .other(let type, let raw):
            try container.encode(type, forKey: .type)
            try container.encode(raw, forKey: .text)
        }
    }

    public var textValue: String {
        switch self {
        case .text(let t):
            return t
        case .image:
            return "[image]"
        case .toolUse(_, let name, let input):
            return "<tool_call>{\"name\":\"\(name)\",\"arguments\":\(input.jsonString())}</tool_call>"
        case .toolResult(_, let content, _):
            return content
        case .other(_, let raw):
            return raw
        }
    }
}

public enum AnthropicMessageContent: Codable, Sendable, Equatable {
    case text(String)
    case blocks([AnthropicContentBlock])

    public var stringValue: String {
        switch self {
        case .text(let s):
            return s
        case .blocks(let blocks):
            return blocks.map(\.textValue).joined(separator: "\n")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .text(str)
            return
        }
        if let blocks = try? container.decode([AnthropicContentBlock].self) {
            self = .blocks(blocks)
            return
        }
        throw DecodingError.typeMismatch(
            AnthropicMessageContent.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected String or [AnthropicContentBlock]")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let s):
            try container.encode(s)
        case .blocks(let blocks):
            try container.encode(blocks)
        }
    }
}

public struct AnthropicInputMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: AnthropicMessageContent
    public let hasEphemeralCacheControl: Bool

    enum CodingKeys: String, CodingKey {
        case role
        case content
    }

    private struct CacheControlProbeBlock: Decodable {
        let cacheControl: AnthropicCacheControl?

        enum CodingKeys: String, CodingKey {
            case cacheControl = "cache_control"
        }
    }

    public init(role: String, content: AnthropicMessageContent, hasEphemeralCacheControl: Bool = false) {
        self.role = role
        self.content = content
        self.hasEphemeralCacheControl = hasEphemeralCacheControl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(String.self, forKey: .role)
        self.content = try container.decode(AnthropicMessageContent.self, forKey: .content)
        if let probes = try? container.decode([CacheControlProbeBlock].self, forKey: .content) {
            self.hasEphemeralCacheControl = probes.contains(where: { $0.cacheControl?.isEphemeral == true })
        } else {
            self.hasEphemeralCacheControl = false
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(content, forKey: .content)
    }

    /// Converts an Anthropic message (including `tool_use` and `tool_result` blocks) into canonical messages.
    public func toCanonicalMessages() -> [CanonicalChatMessage] {
        switch content {
        case .text(let text):
            return [CanonicalChatMessage(role: role, content: text)]
        case .blocks(let blocks):
            var textParts: [String] = []
            var imageAttachments: [ImageAttachment] = []
            var toolCalls: [CanonicalToolCall] = []
            var toolResults: [CanonicalChatMessage] = []

            for block in blocks {
                switch block {
                case .text(let t):
                    if !t.isEmpty { textParts.append(t) }
                case .image(let attachment):
                    imageAttachments.append(attachment)
                case .toolUse(let id, let name, let input):
                    toolCalls.append(
                        CanonicalToolCall(
                            id: id,
                            name: name,
                            argumentsJSON: input.jsonString(prettyPrinted: false),
                            argumentsObject: input
                        )
                    )
                case .toolResult(let toolUseId, let resultContent, let isError):
                    let prefix = (isError == true) ? "[ERROR] " : ""
                    toolResults.append(
                        CanonicalChatMessage(
                            role: "tool",
                            content: "\(prefix)\(resultContent)",
                            toolCallId: toolUseId
                        )
                    )
                case .other(_, let raw):
                    if !raw.isEmpty { textParts.append(raw) }
                }
            }

            var output: [CanonicalChatMessage] = []
            let joinedText = textParts.joined(separator: "\n")
            let imagesPayload = imageAttachments.isEmpty ? nil : imageAttachments

            if !toolResults.isEmpty {
                if !joinedText.isEmpty || imagesPayload != nil {
                    output.append(CanonicalChatMessage(role: role, content: joinedText, images: imagesPayload))
                }
                output.append(contentsOf: toolResults)
                return output
            }

            if !toolCalls.isEmpty {
                output.append(
                    CanonicalChatMessage(
                        role: role,
                        content: joinedText.isEmpty ? nil : joinedText,
                        toolCalls: toolCalls,
                        images: imagesPayload
                    )
                )
                return output
            }

            return [CanonicalChatMessage(role: role, content: joinedText, images: imagesPayload)]
        }
    }
}

public struct AnthropicToolDefinition: Codable, Sendable, Equatable {
    public let name: String
    public let description: String?
    public let inputSchema: JSONValue?
    public let cacheControl: AnthropicCacheControl?

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case inputSchema = "input_schema"
        case cacheControl = "cache_control"
    }

    public init(name: String, description: String? = nil, inputSchema: JSONValue? = nil, cacheControl: AnthropicCacheControl? = nil) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.cacheControl = cacheControl
    }

    public func toCanonical() -> CanonicalToolDefinition {
        CanonicalToolDefinition(
            type: "function",
            function: CanonicalToolFunction(
                name: name,
                description: description,
                parameters: inputSchema
            )
        )
    }
}

public struct AnthropicToolChoice: Codable, Sendable, Equatable {
    public let type: String
    public let name: String?

    public init(type: String, name: String? = nil) {
        self.type = type
        self.name = name
    }

    public func toCanonical() -> CanonicalToolChoice {
        switch type.lowercased() {
        case "none":
            return .none
        case "any":
            return .required
        case "tool":
            if let name, !name.isEmpty {
                return .specific(name: name)
            }
            return .required
        default:
            return .auto
        }
    }
}

public struct AnthropicMessageRequest: Codable, Sendable {
    public let model: String
    public let messages: [AnthropicInputMessage]
    public let system: AnthropicSystemPrompt?
    public let maxTokens: Int?
    public let temperature: Double?
    public let topP: Double?
    public let topK: Int?
    public let stream: Bool?
    public let stopSequences: [String]?
    public let tools: [AnthropicToolDefinition]?
    public let toolChoice: AnthropicToolChoice?

    enum CodingKeys: String, CodingKey {
        case model, messages, system
        case maxTokens = "max_tokens"
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case stream
        case stopSequences = "stop_sequences"
        case tools
        case toolChoice = "tool_choice"
    }

    public init(
        model: String,
        messages: [AnthropicInputMessage],
        system: AnthropicSystemPrompt? = nil,
        maxTokens: Int? = 1024,
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        stream: Bool? = false,
        stopSequences: [String]? = nil,
        tools: [AnthropicToolDefinition]? = nil,
        toolChoice: AnthropicToolChoice? = nil
    ) {
        self.model = model
        self.messages = messages
        self.system = system
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.stream = stream
        self.stopSequences = stopSequences
        self.tools = tools
        self.toolChoice = toolChoice
    }

    /// Returns true if any `system`, `tools`, or `messages` block requests ephemeral prompt caching.
    public func hasEphemeralCacheControl() -> Bool {
        if case .blocks(let blocks) = system, blocks.contains(where: { $0.cacheControl?.isEphemeral == true }) {
            return true
        }
        if let tools, tools.contains(where: { $0.cacheControl?.isEphemeral == true }) {
            return true
        }
        if messages.contains(where: \.hasEphemeralCacheControl) {
            return true
        }
        return false
    }
}
