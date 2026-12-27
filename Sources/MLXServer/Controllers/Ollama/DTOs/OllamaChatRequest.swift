import Foundation
import MLXInference

public struct OllamaToolCallFunction: Codable, Sendable, Equatable {
    public let name: String
    public let arguments: JSONValue

    public init(name: String, arguments: JSONValue) {
        self.name = name
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        if let obj = try? container.decode(JSONValue.self, forKey: .arguments) {
            if case .string(let rawStr) = obj, let parsed = try? JSONValue.parse(from: rawStr) {
                self.arguments = parsed
            } else {
                self.arguments = obj
            }
        } else {
            self.arguments = .object([:])
        }
    }

    enum CodingKeys: String, CodingKey {
        case name
        case arguments
    }
}

public struct OllamaToolCall: Codable, Sendable, Equatable {
    public let function: OllamaToolCallFunction

    public init(function: OllamaToolCallFunction) {
        self.function = function
    }
}

public struct OllamaChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String
    public let thinking: String?
    public let images: [String]?
    public let toolCalls: [OllamaToolCall]?
    public let toolName: String?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case thinking
        case images
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }

    public init(
        role: String,
        content: String,
        thinking: String? = nil,
        images: [String]? = nil,
        toolCalls: [OllamaToolCall]? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.thinking = thinking
        self.images = images
        self.toolCalls = toolCalls
        self.toolName = toolName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(String.self, forKey: .role)
        self.content = (try? container.decodeIfPresent(String.self, forKey: .content)) ?? ""
        self.thinking = try container.decodeIfPresent(String.self, forKey: .thinking)
        self.images = try container.decodeIfPresent([String].self, forKey: .images)
        self.toolCalls = try container.decodeIfPresent([OllamaToolCall].self, forKey: .toolCalls)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
    }

    public func toCanonicalValidated() throws -> CanonicalChatMessage {
        var validatedImages: [ImageAttachment]? = nil
        if let rawImages = images, !rawImages.isEmpty {
            var list: [ImageAttachment] = []
            for raw in rawImages {
                list.append(try ImageAttachment.validated(dataURLOrBase64: raw))
            }
            validatedImages = list
        }
        return CanonicalChatMessage(
            role: role,
            content: content,
            name: toolName,
            toolCalls: toolCalls?.map { call in
                CanonicalToolCall(
                    name: call.function.name,
                    argumentsJSON: call.function.arguments.jsonString(prettyPrinted: false),
                    argumentsObject: call.function.arguments
                )
            },
            images: validatedImages
        )
    }

    public func toCanonical() -> CanonicalChatMessage {
        CanonicalChatMessage(
            role: role,
            content: content,
            name: toolName,
            toolCalls: toolCalls?.map { call in
                CanonicalToolCall(
                    name: call.function.name,
                    argumentsJSON: call.function.arguments.jsonString(prettyPrinted: false),
                    argumentsObject: call.function.arguments
                )
            }
        )
    }
}

public struct OllamaOptions: Codable, Sendable {
    public let temperature: Float?
    public let topP: Float?
    public let numPredict: Int?
    public let stop: [String]?

    enum CodingKeys: String, CodingKey {
        case temperature
        case topP = "top_p"
        case numPredict = "num_predict"
        case stop
    }

    public init(
        temperature: Float? = nil,
        topP: Float? = nil,
        numPredict: Int? = nil,
        stop: [String]? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.numPredict = numPredict
        self.stop = stop
    }
}

public struct OllamaChatRequest: Codable, Sendable {
    public let model: String
    public let messages: [OllamaChatMessage]?
    public let prompt: String?
    public let stream: Bool?
    public let options: OllamaOptions?
    public let keepAlive: String?
    public let tools: [OpenAIToolDefinition]?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case prompt
        case stream
        case options
        case keepAlive = "keep_alive"
        case tools
    }

    public init(
        model: String,
        messages: [OllamaChatMessage]? = nil,
        prompt: String? = nil,
        stream: Bool? = true,
        options: OllamaOptions? = nil,
        keepAlive: String? = nil,
        tools: [OpenAIToolDefinition]? = nil
    ) {
        self.model = model
        self.messages = messages
        self.prompt = prompt
        self.stream = stream
        self.options = options
        self.keepAlive = keepAlive
        self.tools = tools
    }
}
