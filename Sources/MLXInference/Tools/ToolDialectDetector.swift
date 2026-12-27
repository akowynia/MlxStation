import Foundation

/// Inspects a model's configuration and tokenizer chat template to identify
/// its native tool-calling dialect and recommended SLM optimization profile.
public struct ToolDialectDetector: Sendable {
    public static let maxTokenizerConfigBytes: Int64 = 2 * 1024 * 1024 // 2 MB safety limit

    private struct TokenizerConfigDTO: Decodable {
        let chatTemplate: ChatTemplateField?

        enum CodingKeys: String, CodingKey {
            case chatTemplate = "chat_template"
        }
    }

    private enum ChatTemplateField: Decodable {
        case single(String)
        case multiple([NamedTemplate])

        struct NamedTemplate: Decodable {
            let name: String?
            let template: String?
        }

        var combinedTemplate: String {
            switch self {
            case .single(let str):
                return str
            case .multiple(let list):
                return list.compactMap(\.template).joined(separator: "\n")
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                self = .single(str)
                return
            }
            if let arr = try? container.decode([NamedTemplate].self) {
                self = .multiple(arr)
                return
            }
            self = .single("")
        }
    }

    public init() {}

    /// Detects tool-calling profile from a model directory (if present) and model identifier.
    public func detect(modelURL: URL?, modelId: String, modelType: String? = nil) -> ModelToolProfile {
        let lowerId = modelId.lowercased()
        let lowerType = modelType?.lowercased()
        let recommendedOpt = recommendOptimizationMode(modelId: lowerId)

        if let modelURL = modelURL,
           let template = loadChatTemplate(from: modelURL),
           !template.isEmpty {
            let profile = detectFromChatTemplate(
                template: template,
                lowerId: lowerId,
                lowerType: lowerType,
                recommendedOpt: recommendedOpt
            )
            return profile
        }

        return detectFromIdentifiers(
            lowerId: lowerId,
            lowerType: lowerType,
            recommendedOpt: recommendedOpt
        )
    }

    private func loadChatTemplate(from modelURL: URL) -> String? {
        let tokenizerConfigURL = modelURL.appendingPathComponent("tokenizer_config.json")
        let chatTemplateJinjaURL = modelURL.appendingPathComponent("chat_template.jinja")
        let fm = FileManager.default

        if fm.fileExists(atPath: chatTemplateJinjaURL.path),
           let attrs = try? fm.attributesOfItem(atPath: chatTemplateJinjaURL.path),
           let size = attrs[.size] as? Int64,
           size <= Self.maxTokenizerConfigBytes,
           let text = try? String(contentsOf: chatTemplateJinjaURL, encoding: .utf8),
           !text.isEmpty {
            return text
        }

        guard fm.fileExists(atPath: tokenizerConfigURL.path),
              let attrs = try? fm.attributesOfItem(atPath: tokenizerConfigURL.path),
              let size = attrs[.size] as? Int64,
              size <= Self.maxTokenizerConfigBytes,
              let data = try? Data(contentsOf: tokenizerConfigURL),
              let decoded = try? JSONDecoder().decode(TokenizerConfigDTO.self, from: data) else {
            return nil
        }

        return decoded.chatTemplate?.combinedTemplate
    }

    private func detectFromChatTemplate(
        template: String,
        lowerId: String,
        lowerType: String?,
        recommendedOpt: SLMOptimizationMode
    ) -> ModelToolProfile {
        let hasToolsLogic = template.contains("tools")

        if template.contains("<|channel|>") && (template.contains("commentary") || lowerType == "gpt_oss" || lowerId.contains("gpt-oss")) {
            return ModelToolProfile(
                dialect: .harmony,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "harmony"
            )
        }

        if template.contains("<function=") || template.contains("<parameter=") {
            return ModelToolProfile(
                dialect: .qwen3XML,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "qwen3"
            )
        }

        if template.contains("<|tool_call>") || template.contains("<tool_call|>") {
            return ModelToolProfile(
                dialect: .gemmaNative,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "gemma"
            )
        }

        if template.contains("[TOOL_CALLS]") {
            return ModelToolProfile(
                dialect: .mistralToolCalls,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "mistral"
            )
        }

        if template.contains("<|python_tag|>") {
            return ModelToolProfile(
                dialect: .llama3Python,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "llama"
            )
        }

        if template.contains("<tool_call>") {
            return ModelToolProfile(
                dialect: .hermesJSON,
                supportsNativeToolsTemplate: hasToolsLogic,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "qwen"
            )
        }

        if hasToolsLogic {
            return ModelToolProfile(
                dialect: .hermesJSON,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType
            )
        }

        return ModelToolProfile(
            dialect: .promptBridge,
            supportsNativeToolsTemplate: false,
            recommendedOptimization: recommendedOpt,
            modelFamily: lowerType
        )
    }

    private func detectFromIdentifiers(
        lowerId: String,
        lowerType: String?,
        recommendedOpt: SLMOptimizationMode
    ) -> ModelToolProfile {
        if lowerType == "gpt_oss" || lowerId.contains("gpt-oss") || lowerId.contains("harmony") {
            return ModelToolProfile(
                dialect: .harmony,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: "gpt_oss"
            )
        }

        if lowerId.contains("qwen3") && lowerId.contains("coder") {
            return ModelToolProfile(
                dialect: .qwen3XML,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: "qwen3"
            )
        }

        if lowerId.contains("qwen") || lowerType == "qwen2" || lowerType == "qwen3" || lowerType == "qwen3_moe" || lowerId.contains("hermes") {
            return ModelToolProfile(
                dialect: .hermesJSON,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: lowerType ?? "qwen"
            )
        }

        if lowerId.contains("llama-3.1") || lowerId.contains("llama-3.2") || lowerId.contains("llama-3.3") || lowerId.contains("llama3") || lowerType == "llama" {
            return ModelToolProfile(
                dialect: .llama3Python,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: "llama"
            )
        }

        if lowerId.contains("mistral") || lowerId.contains("ministral") || lowerType == "mistral" {
            return ModelToolProfile(
                dialect: .mistralToolCalls,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: "mistral"
            )
        }

        if lowerId.contains("gemma-4") || lowerId.contains("gemma4") || lowerId.contains("functiongemma") || lowerType == "gemma4" {
            return ModelToolProfile(
                dialect: .gemmaNative,
                supportsNativeToolsTemplate: true,
                recommendedOptimization: recommendedOpt,
                modelFamily: "gemma4"
            )
        }

        if lowerId.contains("gemma-2") || lowerId.contains("gemma2") || lowerId.contains("tinyllama") {
            return ModelToolProfile(
                dialect: .promptBridge,
                supportsNativeToolsTemplate: false,
                recommendedOptimization: .minimal,
                modelFamily: lowerType ?? "gemma"
            )
        }

        return ModelToolProfile(
            dialect: .promptBridge,
            supportsNativeToolsTemplate: false,
            recommendedOptimization: recommendedOpt,
            modelFamily: lowerType
        )
    }

    private func recommendOptimizationMode(modelId lowerId: String) -> SLMOptimizationMode {
        let tinyMarkers = ["0.5b", "1b", "1.5b", "1.7b", "2b", "3b", "3.8b", "4b"]
        if tinyMarkers.contains(where: { lowerId.contains($0) }) {
            return .compact
        }
        return .compact
    }
}
