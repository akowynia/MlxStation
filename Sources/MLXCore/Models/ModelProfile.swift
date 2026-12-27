import Foundation
import GRDB

public enum PreferredEngineOption: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "auto"
    case nativeSwift = "native_swift"
    case pythonMLX = "python_mlx"

    public var id: String { rawValue }
}

public enum StructuredDecodingMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "auto"
    case strictGrammar = "strict_grammar"
    case repairOnly = "repair_only"

    public var id: String { rawValue }
}

public enum ModelProfilePreset: String, CaseIterable, Sendable, Identifiable {
    case balanced = "balanced"
    case maxSpeed = "max_speed"
    case coding = "coding"
    case creative = "creative"
    case longContextLowRAM = "long_context_low_ram"

    public var id: String { rawValue }
}

public struct ModelProfileRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "model_profiles"

    public var id: String { modelId }
    public var modelId: String
    public var preferredEngine: String
    public var temperature: Double
    public var topP: Double
    public var topK: Int
    public var minP: Double
    public var xtcProbability: Double
    public var xtcThreshold: Double
    public var maxTokens: Int
    public var contextLength: Int?
    public var repetitionPenalty: Double
    public var repetitionContextSize: Int
    public var presencePenalty: Double
    public var presenceContextSize: Int
    public var frequencyPenalty: Double
    public var frequencyContextSize: Int
    public var seed: Int64?
    public var stopSequencesJSON: String
    public var systemPrompt: String
    public var kvBits: Int?
    public var kvGroupSize: Int
    public var quantizedKVStart: Int
    public var prefillStepSize: Int
    public var promptCachingEnabled: Bool
    public var wiredMemoryLimitEnabled: Bool
    public var warmupOnLoad: Bool
    public var draftModelId: String?
    public var numDraftTokens: Int
    public var enableThinking: Bool?
    public var adapterPath: String?
    public var structuredDecodingMode: String
    public var pinInMemory: Bool
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case modelId = "model_id"
        case preferredEngine = "preferred_engine"
        case temperature
        case topP = "top_p"
        case topK = "top_k"
        case minP = "min_p"
        case xtcProbability = "xtc_probability"
        case xtcThreshold = "xtc_threshold"
        case maxTokens = "max_tokens"
        case contextLength = "context_length"
        case repetitionPenalty = "repetition_penalty"
        case repetitionContextSize = "repetition_context_size"
        case presencePenalty = "presence_penalty"
        case presenceContextSize = "presence_context_size"
        case frequencyPenalty = "frequency_penalty"
        case frequencyContextSize = "frequency_context_size"
        case seed
        case stopSequencesJSON = "stop_sequences_json"
        case systemPrompt = "system_prompt"
        case kvBits = "kv_bits"
        case kvGroupSize = "kv_group_size"
        case quantizedKVStart = "quantized_kv_start"
        case prefillStepSize = "prefill_step_size"
        case promptCachingEnabled = "prompt_caching_enabled"
        case wiredMemoryLimitEnabled = "wired_memory_limit_enabled"
        case warmupOnLoad = "warmup_on_load"
        case draftModelId = "draft_model_id"
        case numDraftTokens = "num_draft_tokens"
        case enableThinking = "enable_thinking"
        case adapterPath = "adapter_path"
        case structuredDecodingMode = "structured_decoding_mode"
        case pinInMemory = "pin_in_memory"
        case updatedAt = "updated_at"
    }

    public init(
        modelId: String,
        preferredEngine: PreferredEngineOption = .auto,
        temperature: Double = 0.7,
        topP: Double = 0.9,
        topK: Int = 0,
        minP: Double = 0.0,
        xtcProbability: Double = 0.0,
        xtcThreshold: Double = 0.1,
        maxTokens: Int = 2048,
        contextLength: Int? = nil,
        repetitionPenalty: Double = 1.0,
        repetitionContextSize: Int = 20,
        presencePenalty: Double = 0.0,
        presenceContextSize: Int = 20,
        frequencyPenalty: Double = 0.0,
        frequencyContextSize: Int = 20,
        seed: Int64? = nil,
        stopSequences: [String] = [],
        systemPrompt: String = "",
        kvBits: Int? = nil,
        kvGroupSize: Int = 64,
        quantizedKVStart: Int = 0,
        prefillStepSize: Int = 2048,
        promptCachingEnabled: Bool = true,
        wiredMemoryLimitEnabled: Bool = true,
        warmupOnLoad: Bool = true,
        draftModelId: String? = nil,
        numDraftTokens: Int = 3,
        enableThinking: Bool? = nil,
        adapterPath: String? = nil,
        structuredDecodingMode: StructuredDecodingMode = .auto,
        pinInMemory: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.modelId = modelId
        self.preferredEngine = preferredEngine.rawValue
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.xtcProbability = xtcProbability
        self.xtcThreshold = xtcThreshold
        self.maxTokens = maxTokens
        self.contextLength = contextLength
        self.repetitionPenalty = repetitionPenalty
        self.repetitionContextSize = repetitionContextSize
        self.presencePenalty = presencePenalty
        self.presenceContextSize = presenceContextSize
        self.frequencyPenalty = frequencyPenalty
        self.frequencyContextSize = frequencyContextSize
        self.seed = seed
        self.stopSequencesJSON = Self.encodeStopSequences(stopSequences)
        self.systemPrompt = systemPrompt
        self.kvBits = kvBits
        self.kvGroupSize = kvGroupSize
        self.quantizedKVStart = quantizedKVStart
        self.prefillStepSize = prefillStepSize
        self.promptCachingEnabled = promptCachingEnabled
        self.wiredMemoryLimitEnabled = wiredMemoryLimitEnabled
        self.warmupOnLoad = warmupOnLoad
        self.draftModelId = draftModelId
        self.numDraftTokens = numDraftTokens
        self.enableThinking = enableThinking
        self.adapterPath = adapterPath
        self.structuredDecodingMode = structuredDecodingMode.rawValue
        self.pinInMemory = pinInMemory
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        modelId = try container.decode(String.self, forKey: .modelId)
        preferredEngine = try container.decodeIfPresent(String.self, forKey: .preferredEngine) ?? PreferredEngineOption.auto.rawValue
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        topP = try container.decodeIfPresent(Double.self, forKey: .topP) ?? 0.9
        topK = try container.decodeIfPresent(Int.self, forKey: .topK) ?? 0
        minP = try container.decodeIfPresent(Double.self, forKey: .minP) ?? 0.0
        xtcProbability = try container.decodeIfPresent(Double.self, forKey: .xtcProbability) ?? 0.0
        xtcThreshold = try container.decodeIfPresent(Double.self, forKey: .xtcThreshold) ?? 0.1
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 2048
        contextLength = try container.decodeIfPresent(Int.self, forKey: .contextLength)
        repetitionPenalty = try container.decodeIfPresent(Double.self, forKey: .repetitionPenalty) ?? 1.0
        repetitionContextSize = try container.decodeIfPresent(Int.self, forKey: .repetitionContextSize) ?? 20
        presencePenalty = try container.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? 0.0
        presenceContextSize = try container.decodeIfPresent(Int.self, forKey: .presenceContextSize) ?? 20
        frequencyPenalty = try container.decodeIfPresent(Double.self, forKey: .frequencyPenalty) ?? 0.0
        frequencyContextSize = try container.decodeIfPresent(Int.self, forKey: .frequencyContextSize) ?? 20
        seed = try container.decodeIfPresent(Int64.self, forKey: .seed)
        stopSequencesJSON = try container.decodeIfPresent(String.self, forKey: .stopSequencesJSON) ?? "[]"
        systemPrompt = try container.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        kvBits = try container.decodeIfPresent(Int.self, forKey: .kvBits)
        kvGroupSize = try container.decodeIfPresent(Int.self, forKey: .kvGroupSize) ?? 64
        quantizedKVStart = try container.decodeIfPresent(Int.self, forKey: .quantizedKVStart) ?? 0
        prefillStepSize = try container.decodeIfPresent(Int.self, forKey: .prefillStepSize) ?? 2048
        promptCachingEnabled = try container.decodeIfPresent(Bool.self, forKey: .promptCachingEnabled) ?? true
        wiredMemoryLimitEnabled = try container.decodeIfPresent(Bool.self, forKey: .wiredMemoryLimitEnabled) ?? true
        warmupOnLoad = try container.decodeIfPresent(Bool.self, forKey: .warmupOnLoad) ?? true
        draftModelId = try container.decodeIfPresent(String.self, forKey: .draftModelId)
        numDraftTokens = try container.decodeIfPresent(Int.self, forKey: .numDraftTokens) ?? 3
        enableThinking = try container.decodeIfPresent(Bool.self, forKey: .enableThinking)
        adapterPath = try container.decodeIfPresent(String.self, forKey: .adapterPath)
        structuredDecodingMode = try container.decodeIfPresent(String.self, forKey: .structuredDecodingMode) ?? StructuredDecodingMode.auto.rawValue
        pinInMemory = try container.decodeIfPresent(Bool.self, forKey: .pinInMemory) ?? false
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var preferredEngineOption: PreferredEngineOption {
        get { PreferredEngineOption(rawValue: preferredEngine) ?? .auto }
        set { preferredEngine = newValue.rawValue }
    }

    public var structuredDecodingModeOption: StructuredDecodingMode {
        get { StructuredDecodingMode(rawValue: structuredDecodingMode) ?? .auto }
        set { structuredDecodingMode = newValue.rawValue }
    }

    public var stopSequences: [String] {
        get { Self.decodeStopSequences(stopSequencesJSON) }
        set { stopSequencesJSON = Self.encodeStopSequences(newValue) }
    }

    public func sanitized() -> ModelProfileRecord {
        var copy = self
        copy.preferredEngine = (PreferredEngineOption(rawValue: preferredEngine) ?? .auto).rawValue
        copy.structuredDecodingMode = (StructuredDecodingMode(rawValue: structuredDecodingMode) ?? .auto).rawValue
        copy.temperature = min(max(temperature, 0.0), 2.0)
        copy.topP = min(max(topP, 0.01), 1.0)
        copy.topK = min(max(topK, 0), 500)
        copy.minP = min(max(minP, 0.0), 0.9)
        copy.xtcProbability = min(max(xtcProbability, 0.0), 1.0)
        copy.xtcThreshold = min(max(xtcThreshold, 0.0), 0.5)
        copy.maxTokens = min(max(maxTokens, 1), 32768)
        if let ctx = contextLength {
            copy.contextLength = min(max(ctx, 512), 262144)
        }
        copy.repetitionPenalty = min(max(repetitionPenalty, 0.5), 2.5)
        copy.repetitionContextSize = min(max(repetitionContextSize, 1), 512)
        copy.presencePenalty = min(max(presencePenalty, -2.0), 2.0)
        copy.presenceContextSize = min(max(presenceContextSize, 1), 512)
        copy.frequencyPenalty = min(max(frequencyPenalty, -2.0), 2.0)
        copy.frequencyContextSize = min(max(frequencyContextSize, 1), 512)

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

        if let draft = draftModelId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !draft.isEmpty,
           draft != modelId {
            copy.draftModelId = draft
        } else {
            copy.draftModelId = nil
        }

        if let rawAdapter = adapterPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawAdapter.isEmpty,
           !rawAdapter.contains("\0") {
            let url = URL(fileURLWithPath: rawAdapter)
            if !url.pathComponents.contains("..") {
                copy.adapterPath = url.standardizedFileURL.path
            } else {
                copy.adapterPath = nil
            }
        } else {
            copy.adapterPath = nil
        }

        let cleanedStops = Array(
            stopSequences
                .map { String($0.prefix(128)) }
                .filter { !$0.isEmpty }
                .prefix(16)
        )
        copy.stopSequencesJSON = Self.encodeStopSequences(cleanedStops)

        if systemPrompt.count > 32768 {
            copy.systemPrompt = String(systemPrompt.prefix(32768))
        }
        copy.updatedAt = Date()
        return copy
    }

    public mutating func applyPreset(_ preset: ModelProfilePreset) {
        switch preset {
        case .balanced:
            temperature = 0.7
            topP = 0.9
            topK = 40
            minP = 0.05
            repetitionPenalty = 1.05
            presencePenalty = 0.0
            frequencyPenalty = 0.0
            kvBits = nil
            prefillStepSize = 2048
            promptCachingEnabled = true
            wiredMemoryLimitEnabled = true
            warmupOnLoad = true
        case .maxSpeed:
            temperature = 0.6
            topP = 0.95
            topK = 40
            minP = 0.05
            repetitionPenalty = 1.0
            presencePenalty = 0.0
            frequencyPenalty = 0.0
            kvBits = 8
            quantizedKVStart = 512
            prefillStepSize = 4096
            promptCachingEnabled = true
            wiredMemoryLimitEnabled = true
            warmupOnLoad = true
            numDraftTokens = 4
        case .coding:
            temperature = 0.2
            topP = 0.95
            topK = 40
            minP = 0.05
            repetitionPenalty = 1.05
            presencePenalty = 0.0
            frequencyPenalty = 0.0
            maxTokens = 4096
            prefillStepSize = 2048
            promptCachingEnabled = true
            wiredMemoryLimitEnabled = true
            warmupOnLoad = true
        case .creative:
            temperature = 1.0
            topP = 0.95
            topK = 64
            minP = 0.05
            xtcProbability = 0.1
            xtcThreshold = 0.1
            repetitionPenalty = 1.1
            presencePenalty = 0.2
            kvBits = nil
            promptCachingEnabled = true
        case .longContextLowRAM:
            contextLength = 32768
            kvBits = 4
            kvGroupSize = 64
            quantizedKVStart = 0
            prefillStepSize = 1024
            promptCachingEnabled = true
            wiredMemoryLimitEnabled = true
            warmupOnLoad = true
        }
        self = self.sanitized()
    }

    public static func defaultProfile(forModelId modelId: String) -> ModelProfileRecord {
        ModelProfileRecord(modelId: modelId)
    }

    public static func fromGenerationConfig(at modelURL: URL, modelId: String) -> ModelProfileRecord? {
        let fm = FileManager.default
        let genConfigURL = modelURL.appendingPathComponent("generation_config.json")
        let configURL = modelURL.appendingPathComponent("config.json")

        var profile = ModelProfileRecord(modelId: modelId)
        var foundAny = false

        if let dict = readBoundedJSONDictionary(at: configURL, fileManager: fm) {
            if let temp = dict["temperature"] as? Double { profile.temperature = temp; foundAny = true }
            if let topP = dict["top_p"] as? Double { profile.topP = topP; foundAny = true }
            if let topK = dict["top_k"] as? Int { profile.topK = topK; foundAny = true }
            if let genNested = dict["generation_config"] as? [String: Any] {
                if let temp = genNested["temperature"] as? Double { profile.temperature = temp; foundAny = true }
                if let topP = genNested["top_p"] as? Double { profile.topP = topP; foundAny = true }
                if let topK = genNested["top_k"] as? Int { profile.topK = topK; foundAny = true }
            }
        }

        if let dict = readBoundedJSONDictionary(at: genConfigURL, fileManager: fm) {
            if let temp = dict["temperature"] as? Double { profile.temperature = temp; foundAny = true }
            if let topP = dict["top_p"] as? Double { profile.topP = topP; foundAny = true }
            if let topK = dict["top_k"] as? Int { profile.topK = topK; foundAny = true }
            if let rep = dict["repetition_penalty"] as? Double { profile.repetitionPenalty = rep; foundAny = true }
            if let minP = dict["min_p"] as? Double { profile.minP = minP; foundAny = true }
        }

        return foundAny ? profile.sanitized() : nil
    }

    private static func readBoundedJSONDictionary(at url: URL, fileManager: FileManager) -> [String: Any]? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0,
              size <= 1_048_576,
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func encodeStopSequences(_ list: [String]) -> String {
        guard let data = try? JSONEncoder().encode(list),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func decodeStopSequences(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return list
    }
}
