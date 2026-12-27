import Foundation
import MLXCore

public struct ImageAttachment: Codable, Sendable, Equatable {
    public static let maxImageCount = 4
    public static let maxDecodedBytes = 10 * 1024 * 1024 // 10 MB
    public static let allowedMimeTypes: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/webp",
        "image/gif"
    ]

    public let mimeType: String
    public let base64Data: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case base64Data = "base64_data"
    }

    public init(mimeType: String, base64Data: String) {
        self.mimeType = mimeType
        self.base64Data = base64Data
    }

    /// Validates an inbound image payload (data URI or raw base64), enforcing MIME allowlist, size limits, and magic bytes.
    public static func validated(dataURLOrBase64 raw: String, mimeTypeHint: String? = nil) throws -> ImageAttachment {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw MLXStationError.invalidState("Image attachment cannot be empty")
        }

        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("file://") || lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("ftp://") {
            throw MLXStationError.permissionDenied("Remote or local file URLs are not permitted for image attachments; use base64 or data URI")
        }

        var resolvedMime = mimeTypeHint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var base64Body = trimmed

        if lowered.hasPrefix("data:") {
            guard let commaIndex = trimmed.firstIndex(of: ",") else {
                throw MLXStationError.invalidState("Malformed data URI for image attachment")
            }
            let header = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<commaIndex]).lowercased()
            let parts = header.split(separator: ";").map(String.init)
            guard parts.contains("base64"), let headerMime = parts.first else {
                throw MLXStationError.invalidState("Image data URI must be base64 encoded")
            }
            resolvedMime = normalizeMime(headerMime)
            base64Body = String(trimmed[trimmed.index(after: commaIndex)...])
        } else if let hint = resolvedMime {
            resolvedMime = normalizeMime(hint)
        }

        let cleanBase64 = base64Body.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: " ", with: "")
        // Quick pre-decode upper bound check before allocating full decoded buffer
        if cleanBase64.count > (maxDecodedBytes * 4 / 3 + 16) {
            throw MLXStationError.invalidState("Image attachment exceeds 10 MB size limit")
        }

        guard let decoded = Data(base64Encoded: cleanBase64), !decoded.isEmpty else {
            throw MLXStationError.invalidState("Invalid base64 encoding for image attachment")
        }
        guard decoded.count <= maxDecodedBytes else {
            throw MLXStationError.invalidState("Image attachment exceeds 10 MB size limit")
        }

        guard let detectedMime = detectMimeType(from: decoded) else {
            throw MLXStationError.invalidState("Unsupported or unrecognized image format")
        }
        if let expectedMime = resolvedMime {
            let normalizedExpected = normalizeMime(expectedMime)
            guard allowedMimeTypes.contains(normalizedExpected) else {
                throw MLXStationError.invalidState("Unsupported image MIME type: \(expectedMime)")
            }
            guard normalizedExpected == detectedMime else {
                throw MLXStationError.invalidState("Image content magic bytes (\(detectedMime)) do not match declared MIME type (\(normalizedExpected))")
            }
        }

        return ImageAttachment(mimeType: detectedMime, base64Data: cleanBase64)
    }

    public func decodedData() -> Data? {
        Data(base64Encoded: base64Data)
    }

    private static func normalizeMime(_ mime: String) -> String {
        let lower = mime.lowercased()
        if lower == "image/jpg" { return "image/jpeg" }
        return lower
    }

    private static func detectMimeType(from data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
            && bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A {
            return "image/png"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 6 {
            let header = String(bytes: bytes[0..<6], encoding: .ascii)
            if header == "GIF87a" || header == "GIF89a" {
                return "image/gif"
            }
        }
        if bytes.count >= 12 {
            let riff = String(bytes: bytes[0..<4], encoding: .ascii)
            let webp = String(bytes: bytes[8..<12], encoding: .ascii)
            if riff == "RIFF" && webp == "WEBP" {
                return "image/webp"
            }
        }
        return nil
    }
}

/// Canonical representation of a tool function schema normalized from OpenAI, Anthropic, or Ollama requests.
public struct CanonicalToolFunction: Codable, Sendable, Equatable {
    public let name: String
    public let description: String?
    public let parameters: JSONValue?

    public init(name: String, description: String? = nil, parameters: JSONValue? = nil) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// Canonical tool definition passed through the SLM Tool Bridge pipeline.
public struct CanonicalToolDefinition: Codable, Sendable, Equatable {
    public let type: String
    public let function: CanonicalToolFunction

    public init(type: String = "function", function: CanonicalToolFunction) {
        self.type = type
        self.function = function
    }

    /// Converts to OpenAI-compatible ToolSpec dictionary required by Hugging Face / MLX chat templates.
    public func toToolSpec() -> [String: any Sendable] {
        var fnDict: [String: any Sendable] = [
            "name": function.name
        ]
        if let description = function.description, !description.isEmpty {
            fnDict["description"] = description
        }
        if let paramsDict = function.parameters?.toSendableDictionary() {
            fnDict["parameters"] = paramsDict
        } else {
            fnDict["parameters"] = [
                "type": "object",
                "properties": [String: any Sendable]()
            ] as [String: any Sendable]
        }
        return [
            "type": type,
            "function": fnDict
        ]
    }
}

/// Canonical representation of tool choice policy across OpenAI, Anthropic, and Ollama protocols.
public enum CanonicalToolChoice: Sendable, Equatable {
    case auto
    case none
    case required
    case specific(name: String)

    public var isDisabled: Bool {
        if case .none = self { return true }
        return false
    }
}

/// Canonical representation of a parsed or historical tool call.
public struct CanonicalToolCall: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let argumentsJSON: String
    public let argumentsObject: JSONValue?

    public init(
        id: String = "call_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))",
        name: String,
        argumentsJSON: String,
        argumentsObject: JSONValue? = nil
    ) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.argumentsObject = argumentsObject
    }

    /// Returns parsed arguments as a JSONValue object if valid.
    public func resolvedArgumentsObject() -> JSONValue {
        if let obj = argumentsObject {
            return obj
        }
        if let parsed = try? JSONValue.parse(from: argumentsJSON) {
            return parsed
        }
        return .object([:])
    }
}

/// Canonical conversation message supporting system, user, assistant (with tool_calls), and tool results.
public struct CanonicalChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String?
    public let name: String?
    public let toolCallId: String?
    public let toolCalls: [CanonicalToolCall]?
    public let images: [ImageAttachment]?

    public init(
        role: String,
        content: String? = nil,
        name: String? = nil,
        toolCallId: String? = nil,
        toolCalls: [CanonicalToolCall]? = nil,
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

/// Controls how aggressively tool schemas and catalogs are simplified for 1B-20B models.
public enum SLMOptimizationMode: String, Codable, Sendable, Equatable {
    case raw
    case compact
    case minimal
}

/// Supported native and fallback tool-calling output dialects.
public enum ModelToolDialect: String, Codable, Sendable, Equatable {
    case hermesJSON
    case qwen3XML
    case llama3Python
    case mistralToolCalls
    case gemmaNative
    case harmony
    case promptBridge
}

/// Detected tool capabilities for a loaded model.
public struct ModelToolProfile: Sendable, Equatable {
    public let dialect: ModelToolDialect
    public let supportsNativeToolsTemplate: Bool
    public let recommendedOptimization: SLMOptimizationMode
    public let modelFamily: String?

    public init(
        dialect: ModelToolDialect,
        supportsNativeToolsTemplate: Bool,
        recommendedOptimization: SLMOptimizationMode,
        modelFamily: String? = nil
    ) {
        self.dialect = dialect
        self.supportsNativeToolsTemplate = supportsNativeToolsTemplate
        self.recommendedOptimization = recommendedOptimization
        self.modelFamily = modelFamily
    }
}
