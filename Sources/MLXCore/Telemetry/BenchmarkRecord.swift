import Foundation
import GRDB

public enum BenchmarkSuiteType: String, Codable, Sendable, CaseIterable, Identifiable {
    case quickSpeed = "quick_speed"
    case prefillStress = "prefill_stress"
    case multiTurnCache = "multi_turn_cache"
    case coding = "coding"
    case sustained = "sustained"
    case custom = "custom"

    public var id: String { rawValue }
}

public enum BenchmarkResultStatus: String, Codable, Sendable {
    case completed = "completed"
    case cancelled = "cancelled"
    case failed = "failed"
}

public struct BenchmarkRunRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "benchmark_runs"

    public var id: String
    public var name: String
    public var suiteType: String
    public var promptText: String
    public var iterations: Int
    public var maxTokens: Int
    public var hardwareSummary: String
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case suiteType = "suite_type"
        case promptText = "prompt_text"
        case iterations
        case maxTokens = "max_tokens"
        case hardwareSummary = "hardware_summary"
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        suiteType: BenchmarkSuiteType,
        promptText: String,
        iterations: Int,
        maxTokens: Int,
        hardwareSummary: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.suiteType = suiteType.rawValue
        self.promptText = promptText
        self.iterations = iterations
        self.maxTokens = maxTokens
        self.hardwareSummary = hardwareSummary
        self.createdAt = createdAt
    }

    public var suite: BenchmarkSuiteType {
        BenchmarkSuiteType(rawValue: suiteType) ?? .custom
    }
}

public struct BenchmarkResultRecord: Codable, FetchableRecord, PersistableRecord, TableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "benchmark_results"

    public var id: String
    public var runId: String
    public var modelId: String
    public var engineType: String
    public var profileLabel: String
    public var configSnapshotJSON: String
    public var loadTimeMs: Double
    public var ttftMs: Double
    public var ttftMinMs: Double
    public var ttftMaxMs: Double
    public var promptTokens: Int
    public var promptEvalTps: Double
    public var completionTokens: Int
    public var generationTps: Double
    public var generationTpsP95: Double
    public var generationTpsStddev: Double
    public var endToEndTps: Double
    public var interTokenLatencyMs: Double
    public var interTokenLatencyP95Ms: Double
    public var peakMemoryBytes: Int64
    public var cachedPromptTokens: Int
    public var speculativeAcceptanceRate: Double?
    public var llmfitEstimatedTps: Double?
    public var llmfitFitTier: String?
    public var avgPowerWatts: Double?
    public var tokensPerWatt: Double?
    public var status: String
    public var errorMessage: String?
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case runId = "run_id"
        case modelId = "model_id"
        case engineType = "engine_type"
        case profileLabel = "profile_label"
        case configSnapshotJSON = "config_snapshot_json"
        case loadTimeMs = "load_time_ms"
        case ttftMs = "ttft_ms"
        case ttftMinMs = "ttft_min_ms"
        case ttftMaxMs = "ttft_max_ms"
        case promptTokens = "prompt_tokens"
        case promptEvalTps = "prompt_eval_tps"
        case completionTokens = "completion_tokens"
        case generationTps = "generation_tps"
        case generationTpsP95 = "generation_tps_p95"
        case generationTpsStddev = "generation_tps_stddev"
        case endToEndTps = "end_to_end_tps"
        case interTokenLatencyMs = "inter_token_latency_ms"
        case interTokenLatencyP95Ms = "inter_token_latency_p95_ms"
        case peakMemoryBytes = "peak_memory_bytes"
        case cachedPromptTokens = "cached_prompt_tokens"
        case speculativeAcceptanceRate = "speculative_acceptance_rate"
        case llmfitEstimatedTps = "llmfit_estimated_tps"
        case llmfitFitTier = "llmfit_fit_tier"
        case avgPowerWatts = "avg_power_watts"
        case tokensPerWatt = "tokens_per_watt"
        case status
        case errorMessage = "error_message"
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString,
        runId: String,
        modelId: String,
        engineType: String,
        profileLabel: String = "Default",
        configSnapshotJSON: String = "{}",
        loadTimeMs: Double = 0,
        ttftMs: Double = 0,
        ttftMinMs: Double = 0,
        ttftMaxMs: Double = 0,
        promptTokens: Int = 0,
        promptEvalTps: Double = 0,
        completionTokens: Int = 0,
        generationTps: Double = 0,
        generationTpsP95: Double = 0,
        generationTpsStddev: Double = 0,
        endToEndTps: Double = 0,
        interTokenLatencyMs: Double = 0,
        interTokenLatencyP95Ms: Double = 0,
        peakMemoryBytes: Int64 = 0,
        cachedPromptTokens: Int = 0,
        speculativeAcceptanceRate: Double? = nil,
        llmfitEstimatedTps: Double? = nil,
        llmfitFitTier: String? = nil,
        avgPowerWatts: Double? = nil,
        tokensPerWatt: Double? = nil,
        status: BenchmarkResultStatus = .completed,
        errorMessage: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.runId = runId
        self.modelId = modelId
        self.engineType = engineType
        self.profileLabel = profileLabel
        self.configSnapshotJSON = configSnapshotJSON
        self.loadTimeMs = loadTimeMs
        self.ttftMs = ttftMs
        self.ttftMinMs = ttftMinMs
        self.ttftMaxMs = ttftMaxMs
        self.promptTokens = promptTokens
        self.promptEvalTps = promptEvalTps
        self.completionTokens = completionTokens
        self.generationTps = generationTps
        self.generationTpsP95 = generationTpsP95
        self.generationTpsStddev = generationTpsStddev
        self.endToEndTps = endToEndTps
        self.interTokenLatencyMs = interTokenLatencyMs
        self.interTokenLatencyP95Ms = interTokenLatencyP95Ms
        self.peakMemoryBytes = peakMemoryBytes
        self.cachedPromptTokens = cachedPromptTokens
        self.speculativeAcceptanceRate = speculativeAcceptanceRate
        self.llmfitEstimatedTps = llmfitEstimatedTps
        self.llmfitFitTier = llmfitFitTier
        self.avgPowerWatts = avgPowerWatts
        self.tokensPerWatt = tokensPerWatt
        self.status = status.rawValue
        self.errorMessage = errorMessage
        self.createdAt = createdAt
    }

    public var resultStatus: BenchmarkResultStatus {
        BenchmarkResultStatus(rawValue: status) ?? .completed
    }
}

public enum BenchmarkExportFormatter {
    public static func sanitizeCSVCell(_ value: String) -> String {
        var sanitized = value
        if let first = sanitized.first, ["=", "+", "-", "@", "\t", "\r"].contains(first) {
            sanitized = "'" + sanitized
        }
        let escaped = sanitized.replacingOccurrences(of: "\"", with: "\"\"")
        if escaped.contains(",") || escaped.contains("\"") || escaped.contains("\n") || escaped.contains("\r") {
            return "\"\(escaped)\""
        }
        return escaped
    }

    public static func exportCSV(results: [BenchmarkResultRecord]) -> String {
        let headers = [
            "id", "run_id", "model_id", "engine_type", "profile_label",
            "status", "load_time_ms", "ttft_ms", "ttft_min_ms", "ttft_max_ms",
            "prompt_tokens", "prompt_eval_tps", "completion_tokens",
            "generation_tps", "generation_tps_p95", "generation_tps_stddev",
            "end_to_end_tps", "inter_token_latency_ms", "inter_token_latency_p95_ms",
            "peak_memory_bytes", "cached_prompt_tokens", "speculative_acceptance_rate",
            "llmfit_estimated_tps", "llmfit_fit_tier", "avg_power_watts", "tokens_per_watt", "error_message", "created_at"
        ]
        var lines: [String] = [headers.joined(separator: ",")]
        let formatter = ISO8601DateFormatter()

        for r in results {
            let row: [String] = [
                r.id,
                r.runId,
                r.modelId,
                r.engineType,
                r.profileLabel,
                r.status,
                String(format: "%.2f", r.loadTimeMs),
                String(format: "%.2f", r.ttftMs),
                String(format: "%.2f", r.ttftMinMs),
                String(format: "%.2f", r.ttftMaxMs),
                String(r.promptTokens),
                String(format: "%.2f", r.promptEvalTps),
                String(r.completionTokens),
                String(format: "%.2f", r.generationTps),
                String(format: "%.2f", r.generationTpsP95),
                String(format: "%.2f", r.generationTpsStddev),
                String(format: "%.2f", r.endToEndTps),
                String(format: "%.3f", r.interTokenLatencyMs),
                String(format: "%.3f", r.interTokenLatencyP95Ms),
                String(r.peakMemoryBytes),
                String(r.cachedPromptTokens),
                r.speculativeAcceptanceRate.map { String(format: "%.3f", $0) } ?? "",
                r.llmfitEstimatedTps.map { String(format: "%.2f", $0) } ?? "",
                r.llmfitFitTier ?? "",
                r.avgPowerWatts.map { String(format: "%.2f", $0) } ?? "",
                r.tokensPerWatt.map { String(format: "%.3f", $0) } ?? "",
                r.errorMessage ?? "",
                formatter.string(from: r.createdAt)
            ]
            lines.append(row.map { sanitizeCSVCell($0) }.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    public static func exportJSON(results: [BenchmarkResultRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(results)
    }
}
