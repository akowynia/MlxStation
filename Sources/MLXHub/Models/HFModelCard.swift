import Foundation

public enum HFModelCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case all
    case chat
    case coding
    case vision
    case reasoning
    case embeddings
    case audio
    case math
    case smallFast
    case uncensored

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .chat: return "bubble.left.and.bubble.right"
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .vision: return "eye"
        case .reasoning: return "brain.head.profile"
        case .embeddings: return "point.3.connected.trianglepath.dotted"
        case .audio: return "waveform"
        case .math: return "function"
        case .smallFast: return "bolt"
        case .uncensored: return "eye.trianglebadge.exclamationmark"
        }
    }

    public var titleKey: String {
        "explorer.category.\(rawValue)"
    }

    /// Official Hugging Face pipeline tag used for server-side filtering when supported.
    public var hfPipelineTag: String? {
        switch self {
        case .vision:
            return "image-text-to-text"
        case .embeddings:
            return "feature-extraction"
        case .audio:
            return "automatic-speech-recognition"
        default:
            return nil
        }
    }

    /// Fallback search term sent when browsing a category without explicit user text.
    public var defaultSearchHint: String? {
        switch self {
        case .coding:
            return "coder"
        case .reasoning:
            return "r1"
        case .math:
            return "math"
        case .uncensored:
            return "uncensored"
        default:
            return nil
        }
    }
}

public enum HFModelFamily: String, CaseIterable, Identifiable, Sendable, Codable {
    case all
    case qwen
    case llama
    case gemma
    case deepseek
    case mistral
    case phi
    case smollm
    case whisper
    case other

    public var id: String { rawValue }

    public var titleKey: String {
        "explorer.family.\(rawValue)"
    }
}

public enum HFParameterRange: String, CaseIterable, Identifiable, Sendable, Codable {
    case all
    case tiny
    case small
    case medium
    case large
    case xlarge

    public var id: String { rawValue }

    public var titleKey: String {
        "explorer.params.\(rawValue)"
    }

    public func matches(billions: Double?) -> Bool {
        guard self != .all else { return true }
        guard let b = billions, b > 0 else { return false }
        switch self {
        case .all: return true
        case .tiny: return b <= 3.5
        case .small: return b > 3.5 && b <= 9.5
        case .medium: return b > 9.5 && b <= 33.0
        case .large: return b > 33.0 && b <= 72.0
        case .xlarge: return b > 72.0
        }
    }
}

public struct HFSafetensorsInfo: Sendable, Codable, Equatable {
    public let total: Int64?

    public init(total: Int64? = nil) {
        self.total = total
    }
}

public struct HFModelCard: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let author: String?
    public let downloads: Int
    public let likes: Int
    public let tags: [String]
    public let siblings: [HFModelSibling]
    public let pipelineTag: String?
    public let trendingScore: Double?
    public let lastModified: String?
    public let createdAt: String?
    public let isGated: Bool
    public let isPrivate: Bool
    public let parameterCount: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case author
        case downloads
        case likes
        case tags
        case siblings
        case pipelineTag = "pipeline_tag"
        case trendingScore
        case lastModified
        case createdAt
        case isGated = "gated"
        case isPrivate = "private"
        case safetensors
    }

    public init(
        id: String,
        author: String? = nil,
        downloads: Int = 0,
        likes: Int = 0,
        tags: [String] = [],
        siblings: [HFModelSibling] = [],
        pipelineTag: String? = nil,
        trendingScore: Double? = nil,
        lastModified: String? = nil,
        createdAt: String? = nil,
        isGated: Bool = false,
        isPrivate: Bool = false,
        parameterCount: Int64? = nil
    ) {
        self.id = id
        self.author = author ?? id.split(separator: "/").first.map(String.init)
        self.downloads = downloads
        self.likes = likes
        self.tags = tags
        self.siblings = siblings
        self.pipelineTag = pipelineTag
        self.trendingScore = trendingScore
        self.lastModified = lastModified
        self.createdAt = createdAt
        self.isGated = isGated
        self.isPrivate = isPrivate
        self.parameterCount = parameterCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = try container.decode(String.self, forKey: .id)
        self.id = decodedId
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? decodedId.split(separator: "/").first.map(String.init)
        self.downloads = try container.decodeIfPresent(Int.self, forKey: .downloads) ?? 0
        self.likes = try container.decodeIfPresent(Int.self, forKey: .likes) ?? 0
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.siblings = try container.decodeIfPresent([HFModelSibling].self, forKey: .siblings) ?? []
        self.pipelineTag = try container.decodeIfPresent(String.self, forKey: .pipelineTag)
        self.trendingScore = try container.decodeIfPresent(Double.self, forKey: .trendingScore)
        self.lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        self.createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        self.isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false

        if let boolGated = try? container.decodeIfPresent(Bool.self, forKey: .isGated) {
            self.isGated = boolGated
        } else if let strGated = try? container.decodeIfPresent(String.self, forKey: .isGated) {
            let trimmed = strGated.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.isGated = !trimmed.isEmpty && trimmed != "false" && trimmed != "none"
        } else {
            self.isGated = false
        }

        if let st = try? container.decodeIfPresent(HFSafetensorsInfo.self, forKey: .safetensors) {
            self.parameterCount = st.total
        } else {
            self.parameterCount = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(author, forKey: .author)
        try container.encode(downloads, forKey: .downloads)
        try container.encode(likes, forKey: .likes)
        try container.encode(tags, forKey: .tags)
        try container.encode(siblings, forKey: .siblings)
        try container.encodeIfPresent(pipelineTag, forKey: .pipelineTag)
        try container.encodeIfPresent(trendingScore, forKey: .trendingScore)
        try container.encodeIfPresent(lastModified, forKey: .lastModified)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encode(isGated, forKey: .isGated)
        try container.encode(isPrivate, forKey: .isPrivate)
        if let parameterCount {
            try container.encode(HFSafetensorsInfo(total: parameterCount), forKey: .safetensors)
        }
    }

    public var modelName: String {
        if let last = id.split(separator: "/").last {
            return String(last)
        }
        return id
    }

    public var totalSizeBytes: Int64 {
        siblings.reduce(0) { $0 + $1.effectiveSize }
    }

    public var lastModifiedDate: Date? {
        Self.parseISO8601(lastModified)
    }

    public var createdAtDate: Date? {
        Self.parseISO8601(createdAt)
    }

    public var quantization: String? {
        let lowerTags = tags.map { $0.lowercased() }
        let knownBits = ["2bit", "3bit", "4bit", "5bit", "6bit", "8bit", "mxfp4", "fp8", "fp16", "bf16"]
        for bit in knownBits {
            if lowerTags.contains(bit) {
                return bit
            }
        }

        let lowerId = id.lowercased()
        for bit in ["mxfp4", "4bit", "8bit", "3bit", "2bit", "5bit", "6bit", "fp16", "bf16", "fp8"] {
            if lowerId.contains(bit) {
                return bit
            }
        }

        if lowerId.contains("2-bit") || lowerTags.contains("2-bit") || lowerId.contains("-q2") { return "2bit" }
        if lowerId.contains("3-bit") || lowerTags.contains("3-bit") || lowerId.contains("-q3") { return "3bit" }
        if lowerId.contains("4-bit") || lowerTags.contains("4-bit") || lowerId.contains("-q4") { return "4bit" }
        if lowerId.contains("5-bit") || lowerTags.contains("5-bit") || lowerId.contains("-q5") { return "5bit" }
        if lowerId.contains("6-bit") || lowerTags.contains("6-bit") || lowerId.contains("-q6") { return "6bit" }
        if lowerId.contains("8-bit") || lowerTags.contains("8-bit") || lowerId.contains("-q8") { return "8bit" }
        if lowerTags.contains("16bit") || lowerId.contains("16bit") || lowerId.contains("f16") { return "fp16" }

        return nil
    }

    public var architecture: String? {
        let lowerId = id.lowercased()
        let knownArchs = [
            "qwen3.5", "qwen3", "qwen2.5", "qwen2", "qwen",
            "llama-4", "llama-3", "llama-2", "llama",
            "gemma-4", "gemma4", "gemma-3", "gemma-2", "gemma",
            "deepseek", "ministral", "devstral", "codestral", "mixtral", "mistral",
            "phi-4", "phi-3", "phi", "smollm",
            "whisper", "kokoro", "parakeet",
            "starcoder", "gpt-oss", "command-r", "granite", "glm"
        ]
        for arch in knownArchs {
            if lowerId.contains(arch) {
                return arch
            }
        }

        for tag in tags {
            let lowerTag = tag.lowercased()
            for arch in ["qwen3", "qwen2", "llama", "mistral", "gemma", "phi", "deepseek", "smollm", "whisper"] {
                if lowerTag.contains(arch) {
                    return arch
                }
            }
        }

        return pipelineTag
    }

    public var modelFamily: HFModelFamily {
        let lowerId = id.lowercased()
        let lowerTags = tags.joined(separator: " ").lowercased()
        let combined = "\(lowerId) \(lowerTags)"

        if lowerId.contains("deepseek") { return .deepseek }
        if lowerId.contains("qwen") { return .qwen }
        if lowerId.contains("llama") { return .llama }
        if lowerId.contains("gemma") { return .gemma }
        if lowerId.contains("mistral") || lowerId.contains("mixtral") || lowerId.contains("ministral") || lowerId.contains("devstral") || lowerId.contains("codestral") { return .mistral }
        if lowerId.contains("phi-") || lowerId.contains("phi3") || lowerId.contains("phi4") { return .phi }
        if lowerId.contains("smollm") || lowerId.contains("smolvlm") { return .smollm }
        if lowerId.contains("whisper") || lowerId.contains("kokoro") || lowerId.contains("parakeet") { return .whisper }

        if combined.contains("deepseek") { return .deepseek }
        if combined.contains("qwen") { return .qwen }
        if combined.contains("llama") { return .llama }
        if combined.contains("gemma") { return .gemma }
        if combined.contains("mistral") { return .mistral }
        if combined.contains("smollm") { return .smollm }
        if combined.contains("whisper") { return .whisper }

        return .other
    }

    public var estimatedParameterCountBillions: Double? {
        if let paramCount = parameterCount, paramCount > 0 {
            return Double(paramCount) / 1_000_000_000.0
        }
        return Self.parseParameterBillions(from: id)
    }

    public var estimatedSizeBytes: Int64 {
        let exact = totalSizeBytes
        if exact > 0 {
            return exact
        }
        guard let billions = estimatedParameterCountBillions, billions > 0 else {
            return 0
        }
        let bytesPerParam: Double
        switch quantization?.lowercased() {
        case "2bit": bytesPerParam = 0.32
        case "3bit": bytesPerParam = 0.45
        case "4bit", "mxfp4": bytesPerParam = 0.58
        case "5bit": bytesPerParam = 0.72
        case "6bit": bytesPerParam = 0.85
        case "8bit", "fp8": bytesPerParam = 1.10
        case "fp16", "bf16": bytesPerParam = 2.05
        default: bytesPerParam = 0.60
        }
        return Int64(billions * bytesPerParam * 1_000_000_000.0)
    }

    public var isEstimatedSize: Bool {
        totalSizeBytes == 0 && estimatedSizeBytes > 0
    }

    public var categories: Set<HFModelCategory> {
        var result = Set<HFModelCategory>()
        let lowerId = id.lowercased()
        let lowerPipe = (pipelineTag ?? "").lowercased()
        let lowerTags = Set(tags.map { $0.lowercased() })

        // Vision / Multimodal
        let visionPipes: Set<String> = ["image-text-to-text", "visual-question-answering", "image-to-text", "any-to-any"]
        if visionPipes.contains(lowerPipe) ||
            lowerId.contains("-vl") ||
            lowerId.contains("vision") ||
            lowerId.contains("vlm") ||
            lowerId.contains("llava") ||
            lowerId.contains("pixtral") ||
            lowerId.contains("smolvlm") ||
            lowerTags.contains("vision") ||
            lowerTags.contains("multimodal") ||
            lowerTags.contains("image-text-to-text") ||
            lowerTags.contains("mlx-vlm") {
            result.insert(.vision)
        }

        // Embeddings / Retrieval
        let embeddingPipes: Set<String> = ["feature-extraction", "sentence-similarity"]
        if embeddingPipes.contains(lowerPipe) ||
            lowerId.contains("embed") ||
            lowerId.contains("bge-") ||
            lowerId.contains("e5-") ||
            lowerId.contains("gte-") ||
            lowerId.contains("rerank") ||
            lowerTags.contains("embeddings") ||
            lowerTags.contains("sentence-transformers") ||
            lowerTags.contains("feature-extraction") {
            result.insert(.embeddings)
        }

        // Audio / Speech
        let audioPipes: Set<String> = ["automatic-speech-recognition", "text-to-speech", "audio-classification", "audio-to-audio"]
        if audioPipes.contains(lowerPipe) ||
            lowerId.contains("whisper") ||
            lowerId.contains("kokoro") ||
            lowerId.contains("parakeet") ||
            lowerId.contains("tts") ||
            lowerId.contains("asr") ||
            lowerTags.contains("audio") ||
            lowerTags.contains("speech") ||
            lowerTags.contains("automatic-speech-recognition") ||
            lowerTags.contains("text-to-speech") {
            result.insert(.audio)
        }

        // Coding
        if lowerId.contains("coder") ||
            lowerId.contains("codestral") ||
            lowerId.contains("devstral") ||
            lowerId.contains("starcoder") ||
            lowerId.contains("code") ||
            lowerId.contains("sql") ||
            lowerTags.contains("code") ||
            lowerTags.contains("coding") {
            result.insert(.coding)
        }

        // Reasoning
        if lowerId.contains("r1") ||
            lowerId.contains("qwq") ||
            lowerId.contains("think") ||
            lowerId.contains("reason") ||
            lowerId.contains("distill") ||
            lowerId.contains("cot") ||
            lowerTags.contains("reasoning") ||
            lowerTags.contains("thinking") {
            result.insert(.reasoning)
        }

        // Math
        if lowerId.contains("math") ||
            lowerId.contains("solver") ||
            lowerTags.contains("math") ||
            lowerTags.contains("mathematics") {
            result.insert(.math)
        }

        // Uncensored / abliterated variants
        let uncensoredIdMarkers: Set<String> = [
            "uncensored", "abliterated", "dolphin", "nsfw", "unaligned", "unfiltered"
        ]
        let uncensoredTagMarkers: Set<String> = [
            "uncensored", "abliterated", "nsfw", "uncensored-llm"
        ]
        if uncensoredIdMarkers.contains(where: { lowerId.contains($0) }) ||
            uncensoredTagMarkers.contains(where: { lowerTags.contains($0) }) {
            result.insert(.uncensored)
        }

        // Small & Fast
        if let billions = estimatedParameterCountBillions, billions > 0 && billions <= 4.5 {
            result.insert(.smallFast)
        }

        // Chat / General text generation
        let isSpecializedOnly = result.contains(.embeddings) || result.contains(.audio)
        if !isSpecializedOnly && (lowerPipe == "text-generation" || lowerPipe == "conversational" || lowerId.contains("instruct") || lowerId.contains("chat") || lowerId.contains("-it") || result.isEmpty) {
            result.insert(.chat)
        }

        return result
    }

    public var primaryCategory: HFModelCategory {
        let cats = categories
        let priority: [HFModelCategory] = [.uncensored, .vision, .embeddings, .audio, .coding, .reasoning, .math, .smallFast, .chat]
        for cat in priority where cats.contains(cat) {
            return cat
        }
        return .chat
    }

    /// Validated HTTPS Hugging Face model card URL for safe external navigation.
    public var huggingfaceURL: URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(".."),
              !trimmed.contains(" "),
              let url = URL(string: "https://huggingface.co/\(trimmed)"),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "huggingface.co" else {
            return nil
        }
        return url
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    private static func parseParameterBillions(from modelId: String) -> Double? {
        let lower = modelId.lowercased()

        // Match MoE shorthand like 8x7b or 8x22b
        if let moeRegex = try? NSRegularExpression(pattern: #"(?:^|[-_/])(\d+)x(\d+(?:\.\d+)?)b(?:$|[-_/])"#),
           let match = moeRegex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let nRange = Range(match.range(at: 1), in: lower),
           let sRange = Range(match.range(at: 2), in: lower),
           let n = Double(lower[nRange]),
           let s = Double(lower[sRange]) {
            return n * s
        }

        // Match standard parameter sizes like 0.5b, 1.5b, 7b, 32b, 70b, e2b, e4b
        if let bRegex = try? NSRegularExpression(pattern: #"(?:^|[-_/a-z])(\d+(?:\.\d+)?)b(?:$|[-_/])"#) {
            let matches = bRegex.matches(in: lower, range: NSRange(lower.startIndex..., in: lower))
            for match in matches {
                if let range = Range(match.range(at: 1), in: lower),
                   let value = Double(lower[range]),
                   value >= 0.1 && value <= 1000.0 {
                    return value
                }
            }
        }

        // Match million-scale sizes like 270m, 500m, 600m
        if let mRegex = try? NSRegularExpression(pattern: #"(?:^|[-_/])(\d+(?:\.\d+)?)m(?:$|[-_/])"#),
           let match = mRegex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let range = Range(match.range(at: 1), in: lower),
           let value = Double(lower[range]),
           value >= 10.0 && value < 1000.0 {
            return value / 1000.0
        }

        return nil
    }
}
