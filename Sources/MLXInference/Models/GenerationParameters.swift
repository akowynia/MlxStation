import Foundation
import MLXCore

public struct GenerationParameters: Sendable, Codable, Equatable {
    public var temperature: Float
    public var topP: Float
    public var topK: Int
    public var minP: Float
    public var xtcProbability: Float
    public var xtcThreshold: Float
    public var maxTokens: Int
    public var stopSequences: [String]
    public var repetitionPenalty: Float
    public var repetitionContextSize: Int
    public var presencePenalty: Float
    public var presenceContextSize: Int
    public var frequencyPenalty: Float
    public var frequencyContextSize: Int
    public var maxKVSize: Int?
    public var kvBits: Int?
    public var kvGroupSize: Int
    public var quantizedKVStart: Int
    public var prefillStepSize: Int
    public var promptCachingEnabled: Bool
    public var wiredMemoryLimitEnabled: Bool
    public var numDraftTokens: Int
    public var enableThinking: Bool?
    public var seed: UInt64?
    public var responseFormatType: String?
    public var responseJsonSchema: String?
    public var structuredDecodingMode: String
    public var diskCacheDir: String?
    public var cacheControlEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case minP = "min_p"
        case xtcProbability = "xtc_probability"
        case xtcThreshold = "xtc_threshold"
        case maxTokens = "max_tokens"
        case stopSequences = "stop_sequences"
        case repetitionPenalty = "repetition_penalty"
        case repetitionContextSize = "repetition_context_size"
        case presencePenalty = "presence_penalty"
        case presenceContextSize = "presence_context_size"
        case frequencyPenalty = "frequency_penalty"
        case frequencyContextSize = "frequency_context_size"
        case maxKVSize = "max_kv_size"
        case kvBits = "kv_bits"
        case kvGroupSize = "kv_group_size"
        case quantizedKVStart = "quantized_kv_start"
        case prefillStepSize = "prefill_step_size"
        case promptCachingEnabled = "prompt_caching_enabled"
        case wiredMemoryLimitEnabled = "wired_memory_limit_enabled"
        case numDraftTokens = "num_draft_tokens"
        case enableThinking = "enable_thinking"
        case seed
        case responseFormatType = "response_format_type"
        case responseJsonSchema = "response_json_schema"
        case structuredDecodingMode = "structured_decoding_mode"
        case diskCacheDir = "disk_cache_dir"
        case cacheControlEnabled = "cache_control_enabled"
    }

    public init(
        temperature: Float = 0.7,
        topP: Float = 0.9,
        topK: Int = 0,
        minP: Float = 0.0,
        xtcProbability: Float = 0.0,
        xtcThreshold: Float = 0.1,
        maxTokens: Int = 512,
        stopSequences: [String] = [],
        repetitionPenalty: Float = 1.0,
        repetitionContextSize: Int = 20,
        presencePenalty: Float = 0.0,
        presenceContextSize: Int = 20,
        frequencyPenalty: Float = 0.0,
        frequencyContextSize: Int = 20,
        maxKVSize: Int? = nil,
        kvBits: Int? = nil,
        kvGroupSize: Int = 64,
        quantizedKVStart: Int = 0,
        prefillStepSize: Int = 2048,
        promptCachingEnabled: Bool = true,
        wiredMemoryLimitEnabled: Bool = true,
        numDraftTokens: Int = 3,
        enableThinking: Bool? = nil,
        seed: UInt64? = nil,
        responseFormatType: String? = nil,
        responseJsonSchema: String? = nil,
        structuredDecodingMode: String = "auto",
        diskCacheDir: String? = nil,
        cacheControlEnabled: Bool = false
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.xtcProbability = xtcProbability
        self.xtcThreshold = xtcThreshold
        self.maxTokens = maxTokens
        self.stopSequences = stopSequences
        self.repetitionPenalty = repetitionPenalty
        self.repetitionContextSize = repetitionContextSize
        self.presencePenalty = presencePenalty
        self.presenceContextSize = presenceContextSize
        self.frequencyPenalty = frequencyPenalty
        self.frequencyContextSize = frequencyContextSize
        self.maxKVSize = maxKVSize
        self.kvBits = kvBits
        self.kvGroupSize = kvGroupSize
        self.quantizedKVStart = quantizedKVStart
        self.prefillStepSize = prefillStepSize
        self.promptCachingEnabled = promptCachingEnabled
        self.wiredMemoryLimitEnabled = wiredMemoryLimitEnabled
        self.numDraftTokens = numDraftTokens
        self.enableThinking = enableThinking
        self.seed = seed
        self.responseFormatType = responseFormatType
        self.responseJsonSchema = responseJsonSchema
        self.structuredDecodingMode = structuredDecodingMode
        self.diskCacheDir = diskCacheDir
        self.cacheControlEnabled = cacheControlEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        temperature = try container.decodeIfPresent(Float.self, forKey: .temperature) ?? 0.7
        topP = try container.decodeIfPresent(Float.self, forKey: .topP) ?? 0.9
        topK = try container.decodeIfPresent(Int.self, forKey: .topK) ?? 0
        minP = try container.decodeIfPresent(Float.self, forKey: .minP) ?? 0.0
        xtcProbability = try container.decodeIfPresent(Float.self, forKey: .xtcProbability) ?? 0.0
        xtcThreshold = try container.decodeIfPresent(Float.self, forKey: .xtcThreshold) ?? 0.1
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 512
        stopSequences = try container.decodeIfPresent([String].self, forKey: .stopSequences) ?? []
        repetitionPenalty = try container.decodeIfPresent(Float.self, forKey: .repetitionPenalty) ?? 1.0
        repetitionContextSize = try container.decodeIfPresent(Int.self, forKey: .repetitionContextSize) ?? 20
        presencePenalty = try container.decodeIfPresent(Float.self, forKey: .presencePenalty) ?? 0.0
        presenceContextSize = try container.decodeIfPresent(Int.self, forKey: .presenceContextSize) ?? 20
        frequencyPenalty = try container.decodeIfPresent(Float.self, forKey: .frequencyPenalty) ?? 0.0
        frequencyContextSize = try container.decodeIfPresent(Int.self, forKey: .frequencyContextSize) ?? 20
        maxKVSize = try container.decodeIfPresent(Int.self, forKey: .maxKVSize)
        kvBits = try container.decodeIfPresent(Int.self, forKey: .kvBits)
        kvGroupSize = try container.decodeIfPresent(Int.self, forKey: .kvGroupSize) ?? 64
        quantizedKVStart = try container.decodeIfPresent(Int.self, forKey: .quantizedKVStart) ?? 0
        prefillStepSize = try container.decodeIfPresent(Int.self, forKey: .prefillStepSize) ?? 2048
        promptCachingEnabled = try container.decodeIfPresent(Bool.self, forKey: .promptCachingEnabled) ?? true
        wiredMemoryLimitEnabled = try container.decodeIfPresent(Bool.self, forKey: .wiredMemoryLimitEnabled) ?? true
        numDraftTokens = try container.decodeIfPresent(Int.self, forKey: .numDraftTokens) ?? 3
        enableThinking = try container.decodeIfPresent(Bool.self, forKey: .enableThinking)
        seed = try container.decodeIfPresent(UInt64.self, forKey: .seed)
        responseFormatType = try container.decodeIfPresent(String.self, forKey: .responseFormatType)
        responseJsonSchema = try container.decodeIfPresent(String.self, forKey: .responseJsonSchema)
        structuredDecodingMode = try container.decodeIfPresent(String.self, forKey: .structuredDecodingMode) ?? "auto"
        diskCacheDir = try container.decodeIfPresent(String.self, forKey: .diskCacheDir)
        cacheControlEnabled = try container.decodeIfPresent(Bool.self, forKey: .cacheControlEnabled) ?? false
    }

    public init(profile: ModelProfileRecord, fallbackContextLength: Int? = nil) {
        let safe = profile.sanitized()
        self.init(
            temperature: Float(safe.temperature),
            topP: Float(safe.topP),
            topK: safe.topK,
            minP: Float(safe.minP),
            xtcProbability: Float(safe.xtcProbability),
            xtcThreshold: Float(safe.xtcThreshold),
            maxTokens: safe.maxTokens,
            stopSequences: safe.stopSequences,
            repetitionPenalty: Float(safe.repetitionPenalty),
            repetitionContextSize: safe.repetitionContextSize,
            presencePenalty: Float(safe.presencePenalty),
            presenceContextSize: safe.presenceContextSize,
            frequencyPenalty: Float(safe.frequencyPenalty),
            frequencyContextSize: safe.frequencyContextSize,
            maxKVSize: safe.contextLength ?? fallbackContextLength,
            kvBits: safe.kvBits,
            kvGroupSize: safe.kvGroupSize,
            quantizedKVStart: safe.quantizedKVStart,
            prefillStepSize: safe.prefillStepSize,
            promptCachingEnabled: safe.promptCachingEnabled,
            wiredMemoryLimitEnabled: safe.wiredMemoryLimitEnabled,
            numDraftTokens: safe.numDraftTokens,
            enableThinking: safe.enableThinking,
            seed: safe.seed.map { UInt64(bitPattern: $0) },
            structuredDecodingMode: safe.structuredDecodingMode
        )
    }

    public func sanitized() -> GenerationParameters {
        var copy = self
        copy.temperature = min(max(temperature, 0.0), 2.0)
        copy.topP = min(max(topP, 0.01), 1.0)
        copy.topK = min(max(topK, 0), 500)
        copy.minP = min(max(minP, 0.0), 0.9)
        copy.xtcProbability = min(max(xtcProbability, 0.0), 1.0)
        copy.xtcThreshold = min(max(xtcThreshold, 0.0), 0.5)
        copy.maxTokens = min(max(maxTokens, 1), 32768)
        copy.stopSequences = Array(
            stopSequences
                .map { String($0.prefix(128)) }
                .filter { !$0.isEmpty }
                .prefix(16)
        )
        copy.repetitionPenalty = min(max(repetitionPenalty, 0.5), 2.5)
        copy.repetitionContextSize = min(max(repetitionContextSize, 1), 512)
        copy.presencePenalty = min(max(presencePenalty, -2.0), 2.0)
        copy.presenceContextSize = min(max(presenceContextSize, 1), 512)
        copy.frequencyPenalty = min(max(frequencyPenalty, -2.0), 2.0)
        copy.frequencyContextSize = min(max(frequencyContextSize, 1), 512)
        if let kv = maxKVSize {
            copy.maxKVSize = min(max(kv, 512), 262144)
        }
        if let bits = kvBits {
            copy.kvBits = (bits == 4 || bits == 8) ? bits : 8
        }
        let allowedGroupSizes = [32, 64, 128]
        if !allowedGroupSizes.contains(kvGroupSize) {
            copy.kvGroupSize = 64
        }
        copy.quantizedKVStart = min(max(quantizedKVStart, 0), 131072)
        copy.prefillStepSize = min(max(prefillStepSize, 128), 8192)
        copy.numDraftTokens = min(max(numDraftTokens, 1), 12)
        if let fmt = responseFormatType?.trimmingCharacters(in: .whitespacesAndNewlines), !fmt.isEmpty {
            let allowed = ["text", "json_object", "json_schema"]
            copy.responseFormatType = allowed.contains(fmt) ? fmt : nil
        } else {
            copy.responseFormatType = nil
        }
        if let schema = responseJsonSchema?.trimmingCharacters(in: .whitespacesAndNewlines), !schema.isEmpty {
            copy.responseJsonSchema = String(schema.prefix(65536))
        } else {
            copy.responseJsonSchema = nil
        }
        let allowedDecodingModes = ["auto", "strict_grammar", "repair_only"]
        let trimmedMode = structuredDecodingMode.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.structuredDecodingMode = allowedDecodingModes.contains(trimmedMode) ? trimmedMode : "auto"
        if let dir = diskCacheDir?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dir.isEmpty,
           !dir.contains("\0"),
           !dir.components(separatedBy: "/").contains("..") {
            copy.diskCacheDir = dir
        } else {
            copy.diskCacheDir = nil
        }
        return copy
    }
}
