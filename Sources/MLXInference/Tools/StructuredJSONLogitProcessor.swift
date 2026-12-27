import Foundation
import MLX
import MLXLMCommon

/// Checks whether a JSON Schema string uses only features supported natively
/// by the deterministic Swift FSM logit processor.
public enum JSONSchemaSupportChecker {
    private static let supportedKeywords: Set<String> = [
        "type",
        "properties",
        "required",
        "additionalProperties",
        "items",
        "enum",
        "description",
        "title",
        "default"
    ]

    private static let unsupportedKeywords: Set<String> = [
        "$ref",
        "$defs",
        "definitions",
        "oneOf",
        "anyOf",
        "allOf",
        "not",
        "pattern",
        "format",
        "if",
        "then",
        "else",
        "dependentRequired",
        "minLength",
        "maxLength",
        "minimum",
        "maximum",
        "patternProperties"
    ]

    public static func isNativelySupported(schemaJSON: String?) -> Bool {
        guard let schemaJSON, !schemaJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return true
        }
        guard let root = try? JSONValue.parse(from: schemaJSON), case .object = root else {
            return false
        }
        return validateNode(root)
    }

    private static func validateNode(_ node: JSONValue) -> Bool {
        guard case .object(let dict) = node else { return true }
        for (key, value) in dict {
            if unsupportedKeywords.contains(key) {
                return false
            }
            if !supportedKeywords.contains(key) {
                return false
            }
            if key == "properties", case .object(let props) = value {
                for (_, propSchema) in props {
                    if !validateNode(propSchema) { return false }
                }
            } else if key == "items" {
                if !validateNode(value) { return false }
            }
        }
        return true
    }
}

/// Recursive schema descriptor used by `JSONGrammarFSM`.
public indirect enum JSONSchemaConstraint: Sendable, Equatable {
    case any
    case string(enumValues: [String]?)
    case integer(enumValues: [Int]?)
    case number
    case boolean
    case null
    case array(items: JSONSchemaConstraint)
    case object(properties: [String: JSONSchemaConstraint], required: Set<String>, additionalProperties: Bool)

    public static func parse(from schemaJSON: String?) -> JSONSchemaConstraint {
        guard let schemaJSON,
              !schemaJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let root = try? JSONValue.parse(from: schemaJSON) else {
            return .object(properties: [:], required: [], additionalProperties: true)
        }
        return parseNode(root)
    }

    private static func parseNode(_ value: JSONValue) -> JSONSchemaConstraint {
        guard case .object(let dict) = value else {
            return .any
        }

        if let enumArray = dict["enum"]?.arrayValue {
            let stringValues = enumArray.compactMap { $0.stringValue }
            if stringValues.count == enumArray.count && !stringValues.isEmpty {
                return .string(enumValues: stringValues)
            }
            let intValues = enumArray.compactMap { item -> Int? in
                if case .int(let n) = item { return n }
                return nil
            }
            if intValues.count == enumArray.count && !intValues.isEmpty {
                return .integer(enumValues: intValues)
            }
        }

        let typeStr = dict["type"]?.stringValue?.lowercased()
        switch typeStr {
        case "string":
            return .string(enumValues: nil)
        case "integer":
            return .integer(enumValues: nil)
        case "number":
            return .number
        case "boolean":
            return .boolean
        case "null":
            return .null
        case "array":
            let itemConstraint = dict["items"].map { parseNode($0) } ?? .any
            return .array(items: itemConstraint)
        case "object":
            var props: [String: JSONSchemaConstraint] = [:]
            if let propDict = dict["properties"]?.objectValue {
                for (k, v) in propDict {
                    props[k] = parseNode(v)
                }
            }
            let req = Set(dict["required"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
            let additional: Bool
            if case .bool(let flag) = dict["additionalProperties"] {
                additional = flag
            } else {
                additional = true
            }
            return .object(properties: props, required: req, additionalProperties: additional)
        default:
            if dict["properties"] != nil {
                var props: [String: JSONSchemaConstraint] = [:]
                if let propDict = dict["properties"]?.objectValue {
                    for (k, v) in propDict {
                        props[k] = parseNode(v)
                    }
                }
                let req = Set(dict["required"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
                let additional: Bool
                if case .bool(let flag) = dict["additionalProperties"] {
                    additional = flag
                } else {
                    additional = true
                }
                return .object(properties: props, required: req, additionalProperties: additional)
            }
            return .any
        }
    }
}

/// Deterministic prefix-accepting JSON & JSON-Schema finite-state validator.
/// Ensures every generated token keeps the output strictly valid JSON conforming to the schema.
public struct JSONGrammarFSM: Sendable {
    private enum FrameKind: Sendable {
        case object(
            properties: [String: JSONSchemaConstraint],
            required: Set<String>,
            additionalProperties: Bool,
            seenKeys: Set<String>,
            expecting: ObjectExpectation,
            currentKey: String
        )
        case array(
            itemConstraint: JSONSchemaConstraint,
            hasItems: Bool,
            expecting: ArrayExpectation
        )
        case string(
            isKey: Bool,
            enumValues: [String]?,
            content: String,
            escaped: Bool
        )
        case literal(
            target: String,
            consumed: Int
        )
        case number(
            isInteger: Bool,
            enumValues: [Int]?,
            buffer: String,
            hasDot: Bool,
            hasExponent: Bool
        )
    }

    private enum ObjectExpectation: Sendable {
        case keyOrEnd
        case key
        case colon
        case value
        case commaOrEnd
    }

    private enum ArrayExpectation: Sendable {
        case valueOrEnd
        case value
        case commaOrEnd
    }

    public let rootConstraint: JSONSchemaConstraint
    private var frames: [FrameKind] = []
    private var rootStarted: Bool = false
    private var rootFinished: Bool = false

    public init(schemaJSON: String? = nil) {
        self.rootConstraint = JSONSchemaConstraint.parse(from: schemaJSON)
    }

    public mutating func reset() {
        frames.removeAll()
        rootStarted = false
        rootFinished = false
    }

    public var isComplete: Bool {
        rootFinished && frames.isEmpty
    }

    public var stateSignature: String {
        "\(rootStarted ? 1 : 0):\(rootFinished ? 1 : 0):\(frames.count)"
    }

    public func canAccept(_ fragment: String) -> Bool {
        guard !fragment.isEmpty else { return false }
        var copy = self
        return copy.advance(fragment)
    }

    public mutating func advance(_ fragment: String) -> Bool {
        for ch in fragment {
            if !consumeCharacter(ch) {
                return false
            }
        }
        return true
    }

    private func isWhitespace(_ ch: Character) -> Bool {
        ch == " " || ch == "\t" || ch == "\n" || ch == "\r"
    }

    private mutating func consumeCharacter(_ ch: Character) -> Bool {
        if rootFinished {
            return isWhitespace(ch)
        }

        if frames.isEmpty {
            if rootStarted {
                return false
            }
            if isWhitespace(ch) {
                return true
            }
            rootStarted = true
            return beginValue(ch, constraint: rootConstraint)
        }

        let topIndex = frames.count - 1
        switch frames[topIndex] {
        case .string(let isKey, let enumValues, var content, let escaped):
            if escaped {
                let validEscapes: Set<Character> = ["\"", "\\", "/", "b", "f", "n", "r", "t", "u"]
                guard validEscapes.contains(ch) else { return false }
                content.append("\\")
                content.append(ch)
                frames[topIndex] = .string(isKey: isKey, enumValues: enumValues, content: content, escaped: false)
                return true
            }
            if ch == "\\" {
                frames[topIndex] = .string(isKey: isKey, enumValues: enumValues, content: content, escaped: true)
                return true
            }
            if ch == "\"" {
                if let enumValues, !enumValues.contains(content) {
                    return false
                }
                frames.removeLast()
                return finishString(content: content, isKey: isKey)
            }
            if ch.isNewline || (ch.asciiValue != nil && ch.asciiValue! < 0x20) {
                return false
            }
            content.append(ch)
            if isKey {
                guard isAllowedKeyPrefix(content) else { return false }
            } else if let enumValues {
                guard enumValues.contains(where: { $0.hasPrefix(content) }) else { return false }
            }
            frames[topIndex] = .string(isKey: isKey, enumValues: enumValues, content: content, escaped: false)
            return true

        case .literal(let target, let consumed):
            let chars = Array(target)
            guard consumed < chars.count, chars[consumed] == ch else { return false }
            let nextConsumed = consumed + 1
            if nextConsumed == chars.count {
                frames.removeLast()
                completeParentValue()
            } else {
                frames[topIndex] = .literal(target: target, consumed: nextConsumed)
            }
            return true

        case .number(let isInteger, let enumValues, var buffer, var hasDot, var hasExponent):
            if ch.isNumber && ch.isASCII {
                buffer.append(ch)
                if let enumValues, !validateIntEnumPrefix(buffer, enumValues: enumValues) {
                    return false
                }
                frames[topIndex] = .number(isInteger: isInteger, enumValues: enumValues, buffer: buffer, hasDot: hasDot, hasExponent: hasExponent)
                return true
            }
            if ch == "." && !isInteger && !hasDot && !hasExponent {
                guard let last = buffer.last, last.isNumber else { return false }
                hasDot = true
                buffer.append(ch)
                frames[topIndex] = .number(isInteger: isInteger, enumValues: enumValues, buffer: buffer, hasDot: hasDot, hasExponent: hasExponent)
                return true
            }
            if (ch == "e" || ch == "E") && !isInteger && !hasExponent {
                guard let last = buffer.last, last.isNumber else { return false }
                hasExponent = true
                buffer.append(ch)
                frames[topIndex] = .number(isInteger: isInteger, enumValues: enumValues, buffer: buffer, hasDot: hasDot, hasExponent: hasExponent)
                return true
            }
            if (ch == "+" || ch == "-") && (buffer.last == "e" || buffer.last == "E") {
                buffer.append(ch)
                frames[topIndex] = .number(isInteger: isInteger, enumValues: enumValues, buffer: buffer, hasDot: hasDot, hasExponent: hasExponent)
                return true
            }
            // Terminate number if valid and re-process delimiter in parent frame
            guard isValidCompletedNumber(buffer, isInteger: isInteger, enumValues: enumValues) else {
                return false
            }
            frames.removeLast()
            completeParentValue()
            return consumeCharacter(ch)

        case .object(let props, let req, let additional, let seenKeys, let expecting, let currentKey):
            if isWhitespace(ch) { return true }
            switch expecting {
            case .keyOrEnd:
                if ch == "}" {
                    guard req.isSubset(of: seenKeys) else { return false }
                    frames.removeLast()
                    completeParentValue()
                    return true
                }
                if ch == "\"" {
                    frames[topIndex] = .object(properties: props, required: req, additionalProperties: additional, seenKeys: seenKeys, expecting: .colon, currentKey: "")
                    frames.append(.string(isKey: true, enumValues: nil, content: "", escaped: false))
                    return true
                }
                return false

            case .key:
                if ch == "\"" {
                    frames[topIndex] = .object(properties: props, required: req, additionalProperties: additional, seenKeys: seenKeys, expecting: .colon, currentKey: "")
                    frames.append(.string(isKey: true, enumValues: nil, content: "", escaped: false))
                    return true
                }
                return false

            case .colon:
                guard ch == ":" else { return false }
                frames[topIndex] = .object(properties: props, required: req, additionalProperties: additional, seenKeys: seenKeys, expecting: .value, currentKey: currentKey)
                return true

            case .value:
                let valueConstraint = props[currentKey] ?? .any
                frames[topIndex] = .object(properties: props, required: req, additionalProperties: additional, seenKeys: seenKeys, expecting: .commaOrEnd, currentKey: currentKey)
                return beginValue(ch, constraint: valueConstraint)

            case .commaOrEnd:
                if ch == "," {
                    guard hasMoreAllowedKeys(props: props, additional: additional, seenKeys: seenKeys) else {
                        return false
                    }
                    frames[topIndex] = .object(properties: props, required: req, additionalProperties: additional, seenKeys: seenKeys, expecting: .key, currentKey: "")
                    return true
                }
                if ch == "}" {
                    guard req.isSubset(of: seenKeys) else { return false }
                    frames.removeLast()
                    completeParentValue()
                    return true
                }
                return false
            }

        case .array(let itemConstraint, let hasItems, let expecting):
            if isWhitespace(ch) { return true }
            switch expecting {
            case .valueOrEnd:
                if ch == "]" {
                    frames.removeLast()
                    completeParentValue()
                    return true
                }
                frames[topIndex] = .array(itemConstraint: itemConstraint, hasItems: true, expecting: .commaOrEnd)
                return beginValue(ch, constraint: itemConstraint)

            case .value:
                frames[topIndex] = .array(itemConstraint: itemConstraint, hasItems: true, expecting: .commaOrEnd)
                return beginValue(ch, constraint: itemConstraint)

            case .commaOrEnd:
                if ch == "," {
                    frames[topIndex] = .array(itemConstraint: itemConstraint, hasItems: hasItems, expecting: .value)
                    return true
                }
                if ch == "]" {
                    frames.removeLast()
                    completeParentValue()
                    return true
                }
                return false
            }
        }
    }

    private mutating func beginValue(_ ch: Character, constraint: JSONSchemaConstraint) -> Bool {
        switch constraint {
        case .object(let props, let req, let additional):
            guard ch == "{" else { return false }
            frames.append(.object(properties: props, required: req, additionalProperties: additional, seenKeys: [], expecting: .keyOrEnd, currentKey: ""))
            return true

        case .array(let itemConstraint):
            guard ch == "[" else { return false }
            frames.append(.array(itemConstraint: itemConstraint, hasItems: false, expecting: .valueOrEnd))
            return true

        case .string(let enumValues):
            guard ch == "\"" else { return false }
            frames.append(.string(isKey: false, enumValues: enumValues, content: "", escaped: false))
            return true

        case .integer(let enumValues):
            guard ch == "-" || (ch.isNumber && ch.isASCII) else { return false }
            let buf = String(ch)
            if let enumValues, !validateIntEnumPrefix(buf, enumValues: enumValues) {
                return false
            }
            frames.append(.number(isInteger: true, enumValues: enumValues, buffer: buf, hasDot: false, hasExponent: false))
            return true

        case .number:
            guard ch == "-" || (ch.isNumber && ch.isASCII) else { return false }
            frames.append(.number(isInteger: false, enumValues: nil, buffer: String(ch), hasDot: false, hasExponent: false))
            return true

        case .boolean:
            if ch == "t" {
                frames.append(.literal(target: "true", consumed: 1))
                return true
            }
            if ch == "f" {
                frames.append(.literal(target: "false", consumed: 1))
                return true
            }
            return false

        case .null:
            guard ch == "n" else { return false }
            frames.append(.literal(target: "null", consumed: 1))
            return true

        case .any:
            if ch == "{" {
                frames.append(.object(properties: [:], required: [], additionalProperties: true, seenKeys: [], expecting: .keyOrEnd, currentKey: ""))
                return true
            }
            if ch == "[" {
                frames.append(.array(itemConstraint: .any, hasItems: false, expecting: .valueOrEnd))
                return true
            }
            if ch == "\"" {
                frames.append(.string(isKey: false, enumValues: nil, content: "", escaped: false))
                return true
            }
            if ch == "t" {
                frames.append(.literal(target: "true", consumed: 1))
                return true
            }
            if ch == "f" {
                frames.append(.literal(target: "false", consumed: 1))
                return true
            }
            if ch == "n" {
                frames.append(.literal(target: "null", consumed: 1))
                return true
            }
            if ch == "-" || (ch.isNumber && ch.isASCII) {
                frames.append(.number(isInteger: false, enumValues: nil, buffer: String(ch), hasDot: false, hasExponent: false))
                return true
            }
            return false
        }
    }

    private mutating func finishString(content: String, isKey: Bool) -> Bool {
        guard isKey else {
            completeParentValue()
            return true
        }
        guard let lastIndex = frames.indices.last,
              case .object(let props, let req, let additional, var seenKeys, _, _) = frames[lastIndex] else {
            return false
        }
        guard !content.isEmpty, !seenKeys.contains(content) else { return false }
        if !additional && props[content] == nil {
            return false
        }
        seenKeys.insert(content)
        frames[lastIndex] = .object(
            properties: props,
            required: req,
            additionalProperties: additional,
            seenKeys: seenKeys,
            expecting: .colon,
            currentKey: content
        )
        return true
    }

    private mutating func completeParentValue() {
        if frames.isEmpty {
            rootFinished = true
        }
    }

    private func isAllowedKeyPrefix(_ prefix: String) -> Bool {
        // Parent frame is immediately beneath the active string frame
        guard frames.count >= 2,
              case .object(let props, _, let additional, let seenKeys, _, _) = frames[frames.count - 2] else {
            return true
        }
        if additional {
            return true
        }
        return props.keys.contains { key in
            !seenKeys.contains(key) && key.hasPrefix(prefix)
        }
    }

    private func hasMoreAllowedKeys(
        props: [String: JSONSchemaConstraint],
        additional: Bool,
        seenKeys: Set<String>
    ) -> Bool {
        if additional { return true }
        return props.keys.contains { !seenKeys.contains($0) }
    }

    private func validateIntEnumPrefix(_ buffer: String, enumValues: [Int]) -> Bool {
        enumValues.contains { String($0).hasPrefix(buffer) }
    }

    private func isValidCompletedNumber(_ buffer: String, isInteger: Bool, enumValues: [Int]?) -> Bool {
        guard !buffer.isEmpty, buffer != "-", !buffer.hasSuffix("."), !buffer.hasSuffix("e"), !buffer.hasSuffix("E"), !buffer.hasSuffix("+"), !buffer.hasSuffix("-") else {
            return false
        }
        if isInteger {
            guard let intVal = Int(buffer) else { return false }
            if let enumValues {
                return enumValues.contains(intVal)
            }
            return true
        }
        return Double(buffer) != nil
    }
}

/// MLXLMCommon `LogitProcessor` masking disallowed vocabulary tokens according to `JSONGrammarFSM`.
public struct StructuredJSONLogitProcessor: LogitProcessor, Sendable {
    public let vocabPieces: [String]
    public let eosTokenIds: Set<Int>
    public private(set) var fsm: JSONGrammarFSM

    public init(
        schemaJSON: String? = nil,
        vocabPieces: [String],
        eosTokenIds: Set<Int>
    ) {
        self.vocabPieces = vocabPieces
        self.eosTokenIds = eosTokenIds
        self.fsm = JSONGrammarFSM(schemaJSON: schemaJSON)
    }

    public mutating func prompt(_ prompt: MLXArray) {
        fsm.reset()
    }

    public func process(logits: MLXArray) -> MLXArray {
        let vocabSize = logits.dim(-1)
        let count = min(vocabSize, vocabPieces.count)
        let isComplete = fsm.isComplete

        var maskValues = [Bool](repeating: false, count: vocabSize)
        var anyAllowed = false

        for idx in 0..<count {
            let allowed: Bool
            if eosTokenIds.contains(idx) {
                allowed = isComplete
            } else if isComplete {
                allowed = false
            } else {
                let piece = vocabPieces[idx]
                allowed = !piece.isEmpty && fsm.canAccept(piece)
            }
            if allowed {
                maskValues[idx] = true
                anyAllowed = true
            }
        }

        // Guard against deadlock if tokenizer vocabulary cannot express the next required byte
        guard anyAllowed else {
            return logits
        }

        let maskArray = MLXArray(maskValues)
        let negInf = MLXArray(-Float.infinity).asType(logits.dtype)
        return MLX.where(maskArray, logits, negInf)
    }

    public mutating func didSample(token: MLXArray) {
        let tokenId = token.item(Int.self)
        guard tokenId >= 0, tokenId < vocabPieces.count else { return }
        if eosTokenIds.contains(tokenId) { return }
        _ = fsm.advance(vocabPieces[tokenId])
    }

    /// Pure-Swift deterministic token selector using the same grammar mask as `process(logits:)`.
    public mutating func selectNextToken(fromScores scores: [Float]) -> Int {
        let count = min(scores.count, vocabPieces.count)
        let isComplete = fsm.isComplete

        var bestIndex = -1
        var bestScore = -Float.infinity

        for idx in 0..<count {
            let allowed: Bool
            if eosTokenIds.contains(idx) {
                allowed = isComplete
            } else if isComplete {
                allowed = false
            } else {
                let piece = vocabPieces[idx]
                allowed = !piece.isEmpty && fsm.canAccept(piece)
            }
            if allowed && scores[idx] > bestScore {
                bestScore = scores[idx]
                bestIndex = idx
            }
        }

        if bestIndex >= 0 && !eosTokenIds.contains(bestIndex) {
            _ = fsm.advance(vocabPieces[bestIndex])
        }
        return bestIndex
    }
}

/// Chains an optional primary `LogitProcessor` (e.g. repetition penalty) with structured JSON masking.
public struct CompositeLogitProcessor: LogitProcessor, Sendable {
    private var primary: (any LogitProcessor)?
    private var jsonProcessor: StructuredJSONLogitProcessor

    public init(primary: (any LogitProcessor)?, jsonProcessor: StructuredJSONLogitProcessor) {
        self.primary = primary
        self.jsonProcessor = jsonProcessor
    }

    public mutating func prompt(_ prompt: MLXArray) {
        primary?.prompt(prompt)
        jsonProcessor.prompt(prompt)
    }

    public func process(logits: MLXArray) -> MLXArray {
        let afterPrimary = primary?.process(logits: logits) ?? logits
        return jsonProcessor.process(logits: afterPrimary)
    }

    public mutating func didSample(token: MLXArray) {
        primary?.didSample(token: token)
        jsonProcessor.didSample(token: token)
    }
}
