import Foundation

/// Recursive Sendable JSON representation used across tool definitions, schemas, and arguments.
public enum JSONValue: Sendable, Equatable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(exactly: value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Converts this JSONValue into Foundation types compatible with `[String: any Sendable]`.
    public func toSendableAny() -> any Sendable {
        switch self {
        case .null:
            return Optional<String>.none as any Sendable
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .array(let items):
            return items.map { $0.toSendableAny() }
        case .object(let dict):
            var result: [String: any Sendable] = [:]
            result.reserveCapacity(dict.count)
            for (key, value) in dict {
                if case .null = value {
                    continue
                }
                result[key] = value.toSendableAny()
            }
            return result
        }
    }

    /// Converts an object JSONValue into a `[String: any Sendable]` dictionary.
    public func toSendableDictionary() -> [String: any Sendable]? {
        guard case .object(let dict) = self else { return nil }
        var result: [String: any Sendable] = [:]
        result.reserveCapacity(dict.count)
        for (key, value) in dict {
            if case .null = value {
                continue
            }
            result[key] = value.toSendableAny()
        }
        return result
    }

    /// Serializes this value into a UTF-8 JSON string.
    public func jsonString(prettyPrinted: Bool = false) -> String {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    /// Parses raw UTF-8 JSON data into a JSONValue.
    public static func parse(from data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Parses a JSON string into a JSONValue.
    public static func parse(from jsonString: String) throws -> JSONValue {
        guard let data = jsonString.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Invalid UTF-8 string")
            )
        }
        return try parse(from: data)
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        // Check Bool before Int/Double to avoid NSNumber bridging booleans to integers.
        if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
            return
        }
        if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
            return
        }
        if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
            return
        }
        if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
            return
        }
        if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
            return
        }
        if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
            return
        }
        throw DecodingError.typeMismatch(
            JSONValue.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}
