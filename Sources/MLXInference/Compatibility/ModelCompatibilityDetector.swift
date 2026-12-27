import Foundation
import MLXCore

public struct ModelCompatibility: Sendable, Equatable {
    public let modelType: String?
    public let architectures: [String]
    public let isNativeSwiftSupported: Bool
    public let recommendedEngine: EngineType
    public let reason: String

    public init(
        modelType: String?,
        architectures: [String] = [],
        isNativeSwiftSupported: Bool,
        recommendedEngine: EngineType,
        reason: String
    ) {
        self.modelType = modelType
        self.architectures = architectures
        self.isNativeSwiftSupported = isNativeSwiftSupported
        self.recommendedEngine = recommendedEngine
        self.reason = reason
    }
}

public final class ModelCompatibilityDetector: Sendable {
    public static let maxConfigFileSizeBytes: Int64 = 1024 * 1024 // 1 MB safety limit

    public static let nativeSupportedTypes: Set<String> = [
        "mistral",
        "llama",
        "phi",
        "phi3",
        "phimoe",
        "gemma",
        "gemma2",
        "gemma3",
        "gemma3_text",
        "gemma3n",
        "qwen2",
        "qwen3",
        "qwen3_moe",
        "starcoder2",
        "cohere",
        "openelm",
        "internlm2",
        "deepseek_v3",
        "granite",
        "granitemoehybrid",
        "mimo",
        "glm4",
        "acereason",
        "falcon_h1",
        "bitnet",
        "smollm3",
        "ernie4_5",
        "lfm2",
        "baichuan_m1",
        "exaone4",
        "gpt_oss",
        "lille-130m",
        "olmoe",
        "olmo2",
        "bailing_moe",
        "lfm2_moe",
        "nanochat",
        "paligemma",
        "qwen2_vl",
        "qwen2_5_vl",
        "qwen3_vl",
        "idefics3",
        "smolvlm"
    ]

    private struct ConfigDTO: Decodable {
        let modelType: String?
        let architectures: [String]?

        enum CodingKeys: String, CodingKey {
            case modelType = "model_type"
            case architectures
        }
    }

    public static func detectCompatibility(modelURL: URL) -> ModelCompatibility {
        let configURL = modelURL.appendingPathComponent("config.json")
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: configURL.path) else {
            return detectFromModelId(modelURL.lastPathComponent)
        }

        do {
            let attributes = try fileManager.attributesOfItem(atPath: configURL.path)
            if let fileSize = attributes[.size] as? Int64, fileSize > maxConfigFileSizeBytes {
                return ModelCompatibility(
                    modelType: nil,
                    isNativeSwiftSupported: false,
                    recommendedEngine: .pythonMLX,
                    reason: "Configuration file exceeds safety size limit (\(fileSize) bytes)"
                )
            }

            let data = try Data(contentsOf: configURL)
            let decoded = try JSONDecoder().decode(ConfigDTO.self, from: data)
            let rawType = decoded.modelType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let archs = decoded.architectures ?? []

            return evaluateCompatibility(modelType: rawType, architectures: archs, fallbackId: modelURL.lastPathComponent)
        } catch {
            return evaluateFallback(error: error, fallbackId: modelURL.lastPathComponent)
        }
    }

    public static func detectFromModelId(_ modelId: String) -> ModelCompatibility {
        let lower = modelId.lowercased()

        if lower.contains("gemma-4") || lower.contains("gemma4") {
            return ModelCompatibility(
                modelType: "gemma4",
                architectures: ["Gemma4ForCausalLM"],
                isNativeSwiftSupported: false,
                recommendedEngine: .pythonMLX,
                reason: "Gemma 4 architecture is not supported by native Swift runtime. Python MLX runtime is required."
            )
        }

        for native in nativeSupportedTypes {
            if lower.contains(native) {
                return ModelCompatibility(
                    modelType: native,
                    isNativeSwiftSupported: true,
                    recommendedEngine: .nativeSwift,
                    reason: "Architecture '\(native)' is natively supported by Swift MLX runtime."
                )
            }
        }

        return ModelCompatibility(
            modelType: nil,
            isNativeSwiftSupported: true,
            recommendedEngine: .nativeSwift,
            reason: "Unknown model architecture from model ID; defaulting to native Swift."
        )
    }

    public static func evaluateCompatibility(
        modelType: String?,
        architectures: [String] = [],
        fallbackId: String
    ) -> ModelCompatibility {
        if let type = modelType, !type.isEmpty {
            if nativeSupportedTypes.contains(type) {
                return ModelCompatibility(
                    modelType: type,
                    architectures: architectures,
                    isNativeSwiftSupported: true,
                    recommendedEngine: .nativeSwift,
                    reason: "Architecture '\(type)' is supported natively by Swift MLX runtime."
                )
            } else {
                return ModelCompatibility(
                    modelType: type,
                    architectures: architectures,
                    isNativeSwiftSupported: false,
                    recommendedEngine: .pythonMLX,
                    reason: "Architecture '\(type)' is unsupported by native Swift runtime. Python MLX runtime is recommended."
                )
            }
        }

        for arch in architectures {
            let lowerArch = arch.lowercased()
            if lowerArch.contains("gemma4") {
                return ModelCompatibility(
                    modelType: "gemma4",
                    architectures: architectures,
                    isNativeSwiftSupported: false,
                    recommendedEngine: .pythonMLX,
                    reason: "Architecture class '\(arch)' requires Python MLX runtime."
                )
            }
        }

        return detectFromModelId(fallbackId)
    }

    private static func evaluateFallback(error: Error, fallbackId: String) -> ModelCompatibility {
        let fallback = detectFromModelId(fallbackId)
        return ModelCompatibility(
            modelType: fallback.modelType,
            architectures: fallback.architectures,
            isNativeSwiftSupported: fallback.isNativeSwiftSupported,
            recommendedEngine: fallback.recommendedEngine,
            reason: "Config parse error (\(error.localizedDescription)); derived from model name: \(fallback.reason)"
        )
    }
}
