import Foundation

public struct IPCToolCallFunction: Codable, Sendable, Equatable {
    public let name: String
    public let arguments: String

    public init(name: String, arguments: String) {
        self.name = name
        self.arguments = arguments
    }
}

public struct IPCToolCall: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let function: IPCToolCallFunction

    public init(id: String, type: String = "function", function: IPCToolCallFunction) {
        self.id = id
        self.type = type
        self.function = function
    }
}

public struct IPCMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String
    public let name: String?
    public let toolCallId: String?
    public let toolCalls: [IPCToolCall]?
    public let images: [ImageAttachment]?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case name
        case toolCallId = "tool_call_id"
        case toolCalls = "tool_calls"
        case images
    }

    public init(
        role: String,
        content: String,
        name: String? = nil,
        toolCallId: String? = nil,
        toolCalls: [IPCToolCall]? = nil,
        images: [ImageAttachment]? = nil
    ) {
        self.role = role
        self.content = content
        self.name = name
        self.toolCallId = toolCallId
        self.toolCalls = toolCalls
        self.images = images
    }
}

public struct IPCRequest: Sendable, Codable {
    public let action: String
    public let modelPath: String?
    public let draftModelPath: String?
    public let adapterPath: String?
    public let warmup: Bool?
    public let wiredMemoryLimit: Bool?
    public let prompt: String?
    public let messages: [IPCMessage]?
    public let tools: [CanonicalToolDefinition]?
    public let params: GenerationParameters?

    enum CodingKeys: String, CodingKey {
        case action
        case modelPath = "model_path"
        case draftModelPath = "draft_model_path"
        case adapterPath = "adapter_path"
        case warmup
        case wiredMemoryLimit = "wired_memory_limit"
        case prompt
        case messages
        case tools
        case params
    }

    public init(
        action: String,
        modelPath: String? = nil,
        draftModelPath: String? = nil,
        adapterPath: String? = nil,
        warmup: Bool? = nil,
        wiredMemoryLimit: Bool? = nil,
        prompt: String? = nil,
        messages: [IPCMessage]? = nil,
        tools: [CanonicalToolDefinition]? = nil,
        params: GenerationParameters? = nil
    ) {
        self.action = action
        self.modelPath = modelPath
        self.draftModelPath = draftModelPath
        self.adapterPath = adapterPath
        self.warmup = warmup
        self.wiredMemoryLimit = wiredMemoryLimit
        self.prompt = prompt
        self.messages = messages
        self.tools = tools
        self.params = params
    }

    public static func ping() -> IPCRequest {
        IPCRequest(action: "ping")
    }

    public static func load(
        modelPath: String,
        draftModelPath: String? = nil,
        adapterPath: String? = nil,
        warmup: Bool = true,
        wiredMemoryLimit: Bool = true
    ) -> IPCRequest {
        IPCRequest(
            action: "load",
            modelPath: modelPath,
            draftModelPath: draftModelPath,
            adapterPath: adapterPath,
            warmup: warmup,
            wiredMemoryLimit: wiredMemoryLimit
        )
    }

    public static func generate(
        prompt: String,
        messages: [IPCMessage]? = nil,
        tools: [CanonicalToolDefinition]? = nil,
        params: GenerationParameters
    ) -> IPCRequest {
        IPCRequest(action: "generate", prompt: prompt, messages: messages, tools: tools, params: params.sanitized())
    }

    public static func abort() -> IPCRequest {
        IPCRequest(action: "abort")
    }

    public static func unload() -> IPCRequest {
        IPCRequest(action: "unload")
    }

    public static func clearCache() -> IPCRequest {
        IPCRequest(action: "clear_cache")
    }
}

public struct IPCResponse: Sendable, Codable {
    public let event: String
    public let modelId: String?
    public let chunk: String?
    public let index: Int?
    public let isFirst: Bool?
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
    public let loadTimeMs: Double?
    public let warning: String?
    public let message: String?

    enum CodingKeys: String, CodingKey {
        case event
        case modelId = "model_id"
        case chunk
        case index
        case isFirst = "is_first"
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case promptEvalTps = "prompt_eval_tps"
        case generationTps = "generation_tps"
        case peakMemoryBytes = "peak_memory_bytes"
        case cachedPromptTokens = "cached_prompt_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case fromDraft = "from_draft"
        case acceptedDraftTokens = "accepted_draft_tokens"
        case totalDraftTokens = "total_draft_tokens"
        case loadTimeMs = "load_time_ms"
        case warning
        case message
    }

    public init(
        event: String,
        modelId: String? = nil,
        chunk: String? = nil,
        index: Int? = nil,
        isFirst: Bool? = nil,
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
        totalDraftTokens: Int? = nil,
        loadTimeMs: Double? = nil,
        warning: String? = nil,
        message: String? = nil
    ) {
        self.event = event
        self.modelId = modelId
        self.chunk = chunk
        self.index = index
        self.isFirst = isFirst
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
        self.loadTimeMs = loadTimeMs
        self.warning = warning
        self.message = message
    }
}
