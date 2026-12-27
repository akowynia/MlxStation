import Foundation

/// Events emitted while parsing a live token stream from local 1B-20B models.
public enum ToolStreamEvent: Sendable, Equatable {
    case text(String)
    case reasoning(String)
    case toolCall(CanonicalToolCall, wasRepaired: Bool)
}

/// Diagnostic trace captured for each tool-call or structured JSON repair attempt.
public struct ToolBridgeRepairTrace: Codable, Sendable, Equatable {
    public let toolName: String?
    public let rawPayload: String
    public let repairedJSON: String
    public let wasRepaired: Bool
    public let appliedRules: [String]

    public init(
        toolName: String? = nil,
        rawPayload: String,
        repairedJSON: String,
        wasRepaired: Bool,
        appliedRules: [String] = []
    ) {
        self.toolName = toolName
        self.rawPayload = rawPayload
        self.repairedJSON = repairedJSON
        self.wasRepaired = wasRepaired
        self.appliedRules = appliedRules
    }
}

/// Snapshot of parser telemetry captured during a single generation stream.
public struct ToolParserTraceSnapshot: Codable, Sendable, Equatable {
    public let reasoningText: String
    public let detectedTagKinds: [String]
    public let repairs: [ToolBridgeRepairTrace]

    public init(
        reasoningText: String,
        detectedTagKinds: [String],
        repairs: [ToolBridgeRepairTrace]
    ) {
        self.reasoningText = reasoningText
        self.detectedTagKinds = detectedTagKinds
        self.repairs = repairs
    }
}

/// Stateful, token-boundary-safe streaming parser that detects and normalizes tool calls
/// across Hermes JSON, Qwen3 XML, Llama python_tag, Mistral [TOOL_CALLS], Gemma native,
/// Harmony, and fallback markdown/raw JSON blocks.
public final class ToolCallStreamParser: @unchecked Sendable {
    public static let maxToolBufferBytes = 262_144 // 256 KB DoS guard
    public static let maxTraceFieldBytes = 32_768 // 32 KB per trace field

    private enum State {
        case normal
        case potentialTag
        case collectingReasoning(endTag: String)
        case collectingToolCall(kind: ToolTagKind)
    }

    private enum ToolTagKind {
        case hermesOrQwenXML        // <tool_call> ... </tool_call>
        case standaloneFunctionXML  // <function=...> ... </function>
        case llamaPythonTag         // <|python_tag|> ... (<|eom_id|> / <|eot_id|> / EOF)
        case mistralToolCalls       // [TOOL_CALLS] ... (</s> / EOF)
        case gemmaNative            // <|tool_call> ... <tool_call|>
        case harmonyChannel         // <|channel|>commentary ... <|call|> or <|end|>
        case markdownJSON           // ```json ... ```
        case rawJSONObject          // {"name": ...} when starts at message/line boundary

        var traceName: String {
            switch self {
            case .hermesOrQwenXML: return "hermes_or_qwen_xml"
            case .standaloneFunctionXML: return "standalone_function_xml"
            case .llamaPythonTag: return "llama_python_tag"
            case .mistralToolCalls: return "mistral_tool_calls"
            case .gemmaNative: return "gemma_native"
            case .harmonyChannel: return "harmony_channel"
            case .markdownJSON: return "markdown_json"
            case .rawJSONObject: return "raw_json_object"
            }
        }
    }

    private struct TagDescriptor {
        let startTag: String
        let kind: Kind

        enum Kind {
            case reasoning(endTag: String)
            case tool(ToolTagKind)
        }
    }

    private static let tagDescriptors: [TagDescriptor] = [
        TagDescriptor(startTag: "<think>", kind: .reasoning(endTag: "</think>")),
        TagDescriptor(startTag: "<thought>", kind: .reasoning(endTag: "</thought>")),
        TagDescriptor(startTag: "<|channel|>analysis", kind: .reasoning(endTag: "<|end|>")),
        TagDescriptor(startTag: "<tool_call>", kind: .tool(.hermesOrQwenXML)),
        TagDescriptor(startTag: "<function=", kind: .tool(.standaloneFunctionXML)),
        TagDescriptor(startTag: "<|python_tag|>", kind: .tool(.llamaPythonTag)),
        TagDescriptor(startTag: "[TOOL_CALLS]", kind: .tool(.mistralToolCalls)),
        TagDescriptor(startTag: "<|tool_call>", kind: .tool(.gemmaNative)),
        TagDescriptor(startTag: "<|channel|>commentary", kind: .tool(.harmonyChannel)),
        TagDescriptor(startTag: "```json", kind: .tool(.markdownJSON))
    ]

    private let allowedToolNames: [String]
    private let toolChoice: CanonicalToolChoice
    private let isolateReasoning: Bool
    private let jsonRepair: JSONRepairEngine
    private var state: State = .normal
    private var buffer: String = ""
    private var hasEmittedNonWhitespaceText = false
    private var tracedReasoning: String = ""
    private var tracedTagKinds: [String] = []
    private var tracedRepairs: [ToolBridgeRepairTrace] = []

    /// Returns a bounded snapshot of reasoning, detected tool tags, and repair traces.
    public func traceSnapshot() -> ToolParserTraceSnapshot {
        ToolParserTraceSnapshot(
            reasoningText: tracedReasoning,
            detectedTagKinds: tracedTagKinds,
            repairs: tracedRepairs
        )
    }

    private func capTraceField(_ text: String) -> String {
        if text.utf8.count <= Self.maxTraceFieldBytes {
            return text
        }
        var end = text.startIndex
        var bytes = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            let chunkBytes = text[end..<next].utf8.count
            if bytes + chunkBytes > Self.maxTraceFieldBytes {
                break
            }
            bytes += chunkBytes
            end = next
        }
        return String(text[..<end]) + "...[truncated]"
    }

    private func appendReasoningTrace(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        if tracedReasoning.utf8.count >= Self.maxTraceFieldBytes {
            return
        }
        tracedReasoning += chunk
        if tracedReasoning.utf8.count > Self.maxTraceFieldBytes {
            tracedReasoning = capTraceField(tracedReasoning)
        }
    }

    private func recordTagKind(_ kind: ToolTagKind) {
        let name = kind.traceName
        if !tracedTagKinds.contains(name) {
            tracedTagKinds.append(name)
        }
    }

    private func recordRepairTrace(
        toolName: String?,
        rawPayload: String,
        repairedJSON: String,
        wasRepaired: Bool,
        appliedRules: [String]
    ) {
        if tracedRepairs.count >= 64 {
            return
        }
        tracedRepairs.append(
            ToolBridgeRepairTrace(
                toolName: toolName,
                rawPayload: capTraceField(rawPayload),
                repairedJSON: capTraceField(repairedJSON),
                wasRepaired: wasRepaired,
                appliedRules: appliedRules
            )
        )
    }

    public init(
        allowedTools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice = .auto,
        isolateReasoning: Bool? = nil,
        jsonRepair: JSONRepairEngine = JSONRepairEngine()
    ) {
        self.allowedToolNames = allowedTools.map(\.function.name)
        self.toolChoice = toolChoice
        self.isolateReasoning = isolateReasoning ?? (!allowedTools.isEmpty && !toolChoice.isDisabled)
        self.jsonRepair = jsonRepair
    }

    private var toolsEnabled: Bool {
        !allowedToolNames.isEmpty && !toolChoice.isDisabled
    }

    /// Processes a newly arrived token chunk and returns zero or more normalized stream events.
    public func processChunk(_ chunk: String) -> [ToolStreamEvent] {
        guard !chunk.isEmpty else { return [] }

        var events: [ToolStreamEvent] = []
        buffer += chunk
        drainBuffer(into: &events, isFinal: false)
        return events
    }

    /// Flushes any buffered content at the end of generation (including truncated tool calls).
    public func finish() -> [ToolStreamEvent] {
        var events: [ToolStreamEvent] = []
        drainBuffer(into: &events, isFinal: true)
        return events
    }

    private func drainBuffer(into events: inout [ToolStreamEvent], isFinal: Bool) {
        while !buffer.isEmpty {
            switch state {
            case .normal:
                if let triggerIndex = findNextTriggerIndex(in: buffer) {
                    if triggerIndex > buffer.startIndex {
                        let leading = String(buffer[..<triggerIndex])
                        emitText(leading, into: &events)
                        buffer = String(buffer[triggerIndex...])
                    }
                    state = .potentialTag
                } else {
                    emitText(buffer, into: &events)
                    buffer = ""
                    return
                }

            case .potentialTag:
                if toolsEnabled && !hasEmittedNonWhitespaceText && buffer.hasPrefix("{") {
                    state = .collectingToolCall(kind: .rawJSONObject)
                    continue
                }

                // Check full descriptor match first (longest match wins for shared prefixes like `<|channel|>`)
                if let exact = Self.tagDescriptors.first(where: { desc in
                    if case .reasoning = desc.kind {
                        return isolateReasoning && buffer.hasPrefix(desc.startTag)
                    }
                    return toolsEnabled && buffer.hasPrefix(desc.startTag)
                }) {
                    switch exact.kind {
                    case .reasoning(let endTag):
                        buffer.removeFirst(exact.startTag.count)
                        state = .collectingReasoning(endTag: endTag)
                    case .tool(let kind):
                        if kind != .standaloneFunctionXML && kind != .harmonyChannel {
                            buffer.removeFirst(exact.startTag.count)
                        }
                        state = .collectingToolCall(kind: kind)
                    }
                    continue
                }

                // Check whether buffer can still become a valid tag prefix
                let possiblePrefix = Self.tagDescriptors.contains { desc in
                    switch desc.kind {
                    case .reasoning:
                        if !isolateReasoning { return false }
                    case .tool:
                        if !toolsEnabled { return false }
                    }
                    return desc.startTag.hasPrefix(buffer)
                }

                if possiblePrefix && !isFinal {
                    return
                }

                // Not a valid tag -> emit first character and continue scanning remaining buffer
                let firstChar = String(buffer.removeFirst())
                emitText(firstChar, into: &events)
                state = .normal

            case .collectingReasoning(let endTag):
                if let endRange = buffer.range(of: endTag) {
                    let reasoningPart = String(buffer[..<endRange.lowerBound])
                    if !reasoningPart.isEmpty {
                        appendReasoningTrace(reasoningPart)
                        events.append(.reasoning(reasoningPart))
                    }
                    buffer = String(buffer[endRange.upperBound...])
                    state = .normal
                } else if isFinal {
                    if !buffer.isEmpty {
                        appendReasoningTrace(buffer)
                        events.append(.reasoning(buffer))
                        buffer = ""
                    }
                    state = .normal
                } else {
                    // Stream safe prefix keeping tail shorter than endTag so split endTags still match
                    let keepCount = max(0, endTag.count - 1)
                    if buffer.count > keepCount {
                        let splitIndex = buffer.index(buffer.endIndex, offsetBy: -keepCount)
                        let safeChunk = String(buffer[..<splitIndex])
                        if !safeChunk.isEmpty {
                            appendReasoningTrace(safeChunk)
                            events.append(.reasoning(safeChunk))
                        }
                        buffer = String(buffer[splitIndex...])
                    }
                    return
                }

            case .collectingToolCall(let kind):
                if buffer.utf8.count > Self.maxToolBufferBytes {
                    emitText(buffer, into: &events)
                    buffer = ""
                    state = .normal
                    return
                }

                if let (payload, remainder) = extractCompletedToolPayload(kind: kind, isFinal: isFinal) {
                    recordTagKind(kind)
                    let parsed = parsePayload(payload, kind: kind)
                    if !parsed.isEmpty {
                        for item in parsed {
                            events.append(.toolCall(item.call, wasRepaired: item.wasRepaired))
                        }
                    } else if kind == .markdownJSON || kind == .rawJSONObject {
                        // Preserve non-tool JSON/markdown blocks as normal assistant text
                        let prefix = (kind == .markdownJSON) ? "```json" : ""
                        emitText(prefix + payload, into: &events)
                    }
                    buffer = remainder
                    state = .normal
                } else {
                    return
                }
            }
        }
    }

    private func emitText(_ text: String, into events: inout [ToolStreamEvent]) {
        guard !text.isEmpty else { return }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hasEmittedNonWhitespaceText = true
        }
        events.append(.text(text))
    }

    private func findNextTriggerIndex(in text: String) -> String.Index? {
        var candidates: [String.Index] = []
        if let idx = text.firstIndex(of: "<") { candidates.append(idx) }
        if toolsEnabled {
            if let idx = text.firstIndex(of: "[") { candidates.append(idx) }
            if let idx = text.firstIndex(of: "`") { candidates.append(idx) }
            if !hasEmittedNonWhitespaceText, let idx = text.firstIndex(of: "{") {
                candidates.append(idx)
            }
        }
        return candidates.min()
    }

    private func extractCompletedToolPayload(kind: ToolTagKind, isFinal: Bool) -> (payload: String, remainder: String)? {
        switch kind {
        case .hermesOrQwenXML:
            if let range = buffer.range(of: "</tool_call>") {
                return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .standaloneFunctionXML:
            if let range = buffer.range(of: "</function>") {
                return (String(buffer[..<range.upperBound]), String(buffer[range.upperBound...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .gemmaNative:
            if let range = buffer.range(of: "<tool_call|>") {
                return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .llamaPythonTag:
            for endMarker in ["<|eom_id|>", "<|eot_id|>", "</|python_tag|>"] {
                if let range = buffer.range(of: endMarker) {
                    return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
                }
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .mistralToolCalls:
            for endMarker in ["</s>", "<|endoftext|>"] {
                if let range = buffer.range(of: endMarker) {
                    return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
                }
            }
            if let balancedEnd = findBalancedJSONEndIndex(in: buffer) {
                let payload = String(buffer[...balancedEnd])
                let after = buffer.index(after: balancedEnd)
                return (payload, String(buffer[after...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .harmonyChannel:
            for endMarker in ["<|call|>", "<|end|>"] {
                if let range = buffer.range(of: endMarker) {
                    return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
                }
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .markdownJSON:
            if let range = buffer.range(of: "```") {
                return (String(buffer[..<range.lowerBound]), String(buffer[range.upperBound...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil

        case .rawJSONObject:
            if let balancedEnd = findBalancedJSONEndIndex(in: buffer) {
                let payload = String(buffer[...balancedEnd])
                let after = buffer.index(after: balancedEnd)
                return (payload, String(buffer[after...]))
            }
            if isFinal {
                return (buffer, "")
            }
            return nil
        }
    }

    private func findBalancedJSONEndIndex(in text: String) -> String.Index? {
        var depth = 0
        var inString = false
        var quoteChar: Character = "\""
        var escaped = false
        var started = false

        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == quoteChar {
                    inString = false
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inString = true
                    quoteChar = ch
                } else if ch == "{" || ch == "[" {
                    started = true
                    depth += 1
                } else if ch == "}" || ch == "]" {
                    if started {
                        depth -= 1
                        if depth == 0 {
                            return idx
                        }
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private func parsePayload(
        _ payload: String,
        kind: ToolTagKind
    ) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        switch kind {
        case .hermesOrQwenXML:
            if payload.contains("<function=") {
                return parseQwenXML(payload)
            }
            return parseJSONToolObjects(payload)

        case .standaloneFunctionXML:
            return parseQwenXML(payload)

        case .llamaPythonTag:
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                return parseJSONToolObjects(trimmed)
            }
            return parsePythonicCall(trimmed)

        case .mistralToolCalls, .markdownJSON, .rawJSONObject:
            return parseJSONToolObjects(payload)

        case .gemmaNative:
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("call:") {
                return parseGemmaCallSyntax(trimmed)
            }
            return parseJSONToolObjects(trimmed)

        case .harmonyChannel:
            return parseHarmonyCall(payload)
        }
    }

    private func parseJSONToolObjects(_ payload: String) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        let repairedResults = jsonRepair.repairAndParseObjects(from: payload)
        var calls: [(call: CanonicalToolCall, wasRepaired: Bool)] = []

        for result in repairedResults {
            guard case .object(let obj) = result.value else { continue }

            let functionObj: [String: JSONValue]
            if let nested = obj["function"]?.objectValue {
                functionObj = nested
            } else {
                functionObj = obj
            }

            guard let rawName = functionObj["name"]?.stringValue else { continue }
            guard let validatedName = validateAllowedToolName(rawName) else { continue }

            let rawArgs = functionObj["arguments"] ?? functionObj["parameters"] ?? obj["arguments"] ?? obj["parameters"] ?? .object([:])
            let argsObject: JSONValue
            var wasRepaired = result.wasRepaired
            var appliedRules = result.appliedRules

            switch rawArgs {
            case .object:
                argsObject = rawArgs
            case .string(let argStr):
                if let repairedArg = jsonRepair.repairAndParseObject(from: argStr) {
                    argsObject = repairedArg.value
                    wasRepaired = wasRepaired || repairedArg.wasRepaired
                    for rule in repairedArg.appliedRules where !appliedRules.contains(rule) {
                        appliedRules.append(rule)
                    }
                    if repairedArg.wasRepaired && !appliedRules.contains("unescaped_args_string_repair") {
                        appliedRules.append("unescaped_args_string_repair")
                    }
                } else {
                    argsObject = .object([:])
                    wasRepaired = true
                    if !appliedRules.contains("unescaped_args_string_repair") {
                        appliedRules.append("unescaped_args_string_repair")
                    }
                }
            default:
                argsObject = .object([:])
            }

            let callId = obj["id"]?.stringValue ?? "call_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"
            let call = CanonicalToolCall(
                id: callId,
                name: validatedName,
                argumentsJSON: argsObject.jsonString(prettyPrinted: false),
                argumentsObject: argsObject
            )
            recordRepairTrace(
                toolName: validatedName,
                rawPayload: payload,
                repairedJSON: call.argumentsJSON,
                wasRepaired: wasRepaired,
                appliedRules: appliedRules
            )
            calls.append((call: call, wasRepaired: wasRepaired))
        }

        return calls
    }

    private func parseQwenXML(_ payload: String) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        var calls: [(call: CanonicalToolCall, wasRepaired: Bool)] = []
        var searchStart = payload.startIndex

        while let fnStart = payload.range(of: "<function=", range: searchStart..<payload.endIndex) {
            guard let nameEnd = payload.range(of: ">", range: fnStart.upperBound..<payload.endIndex) else {
                break
            }
            let rawName = String(payload[fnStart.upperBound..<nameEnd.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let bodyEnd: String.Index
            let nextSearch: String.Index
            if let closeRange = payload.range(of: "</function>", range: nameEnd.upperBound..<payload.endIndex) {
                bodyEnd = closeRange.lowerBound
                nextSearch = closeRange.upperBound
            } else {
                bodyEnd = payload.endIndex
                nextSearch = payload.endIndex
            }

            let fnBody = String(payload[nameEnd.upperBound..<bodyEnd])
            searchStart = nextSearch

            guard let validatedName = validateAllowedToolName(rawName) else { continue }

            var params: [String: JSONValue] = [:]
            var paramCursor = fnBody.startIndex
            while let pStart = fnBody.range(of: "<parameter=", range: paramCursor..<fnBody.endIndex) {
                guard let pNameEnd = fnBody.range(of: ">", range: pStart.upperBound..<fnBody.endIndex) else {
                    break
                }
                let paramName = String(fnBody[pStart.upperBound..<pNameEnd.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let valEnd: String.Index
                if let pClose = fnBody.range(of: "</parameter>", range: pNameEnd.upperBound..<fnBody.endIndex) {
                    valEnd = pClose.lowerBound
                    paramCursor = pClose.upperBound
                } else {
                    valEnd = fnBody.endIndex
                    paramCursor = fnBody.endIndex
                }
                let rawVal = String(fnBody[pNameEnd.upperBound..<valEnd])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                params[paramName] = coerceScalarOrJSON(rawVal)
            }

            let argsObj = JSONValue.object(params)
            let call = CanonicalToolCall(
                name: validatedName,
                argumentsJSON: argsObj.jsonString(prettyPrinted: false),
                argumentsObject: argsObj
            )
            let isTruncated = bodyEnd == payload.endIndex
            var rules = ["qwen_xml_to_json"]
            if isTruncated {
                rules.append("close_unbalanced_xml_tag")
            }
            recordRepairTrace(
                toolName: validatedName,
                rawPayload: payload,
                repairedJSON: call.argumentsJSON,
                wasRepaired: isTruncated,
                appliedRules: rules
            )
            calls.append((call: call, wasRepaired: isTruncated))
        }

        return calls
    }

    private func parsePythonicCall(_ payload: String) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        var text = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("[") && text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let openParen = text.firstIndex(of: "(") else { return [] }
        let rawName = String(text[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let validatedName = validateAllowedToolName(rawName) else { return [] }

        let afterOpen = text.index(after: openParen)
        let inner: String
        if let closeParen = text.lastIndex(of: ")"), closeParen >= afterOpen {
            inner = String(text[afterOpen..<closeParen])
        } else {
            inner = String(text[afterOpen...])
        }

        let params = parseKeyValuePairs(inner, separator: "=")
        let argsObj = JSONValue.object(params)
        let call = CanonicalToolCall(
            name: validatedName,
            argumentsJSON: argsObj.jsonString(prettyPrinted: false),
            argumentsObject: argsObj
        )
        recordRepairTrace(
            toolName: validatedName,
            rawPayload: payload,
            repairedJSON: call.argumentsJSON,
            wasRepaired: true,
            appliedRules: ["pythonic_call_to_json"]
        )
        return [(call: call, wasRepaired: true)]
    }

    private func parseGemmaCallSyntax(_ payload: String) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        // Format: call:tool_name{arg1:<|"|>val<|"|>,arg2:123}
        let body = String(payload.dropFirst("call:".count))
        guard let openBrace = body.firstIndex(of: "{") else { return [] }
        let rawName = String(body[..<openBrace]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let validatedName = validateAllowedToolName(rawName) else { return [] }

        var inner = String(body[body.index(after: openBrace)...])
        if let closeBrace = inner.lastIndex(of: "}") {
            inner = String(inner[..<closeBrace])
        }
        inner = inner.replacingOccurrences(of: "<|\"|>", with: "\"")

        if let repaired = jsonRepair.repairAndParseObject(from: "{\(inner)}") {
            let call = CanonicalToolCall(
                name: validatedName,
                argumentsJSON: repaired.jsonString,
                argumentsObject: repaired.value
            )
            var rules = ["gemma_call_to_json"]
            for rule in repaired.appliedRules where !rules.contains(rule) {
                rules.append(rule)
            }
            recordRepairTrace(
                toolName: validatedName,
                rawPayload: payload,
                repairedJSON: call.argumentsJSON,
                wasRepaired: repaired.wasRepaired,
                appliedRules: rules
            )
            return [(call: call, wasRepaired: repaired.wasRepaired)]
        }

        let params = parseKeyValuePairs(inner, separator: ":")
        let argsObj = JSONValue.object(params)
        let call = CanonicalToolCall(
            name: validatedName,
            argumentsJSON: argsObj.jsonString(prettyPrinted: false),
            argumentsObject: argsObj
        )
        recordRepairTrace(
            toolName: validatedName,
            rawPayload: payload,
            repairedJSON: call.argumentsJSON,
            wasRepaired: true,
            appliedRules: ["gemma_call_to_json", "key_value_fallback"]
        )
        return [(call: call, wasRepaired: true)]
    }

    private func parseHarmonyCall(_ payload: String) -> [(call: CanonicalToolCall, wasRepaired: Bool)] {
        // Format: <|channel|>commentary to=functions.tool_name <|constrain|>json<|message|>{...}
        guard let toRange = payload.range(of: "to=") else { return [] }
        let afterTo = payload[toRange.upperBound...]
        let rawTarget = afterTo.split(whereSeparator: { $0.isWhitespace || $0 == "<" }).first.map(String.init) ?? ""
        let cleanName = rawTarget.hasPrefix("functions.")
            ? String(rawTarget.dropFirst("functions.".count))
            : rawTarget

        guard let validatedName = validateAllowedToolName(cleanName) else { return [] }

        let jsonPart: String
        if let msgRange = payload.range(of: "<|message|>") {
            jsonPart = String(payload[msgRange.upperBound...])
        } else if let firstBrace = payload.firstIndex(of: "{") {
            jsonPart = String(payload[firstBrace...])
        } else {
            jsonPart = "{}"
        }

        if let repaired = jsonRepair.repairAndParseObject(from: jsonPart) {
            let call = CanonicalToolCall(
                name: validatedName,
                argumentsJSON: repaired.jsonString,
                argumentsObject: repaired.value
            )
            var rules = ["harmony_to_json"]
            for rule in repaired.appliedRules where !rules.contains(rule) {
                rules.append(rule)
            }
            recordRepairTrace(
                toolName: validatedName,
                rawPayload: payload,
                repairedJSON: call.argumentsJSON,
                wasRepaired: repaired.wasRepaired,
                appliedRules: rules
            )
            return [(call: call, wasRepaired: repaired.wasRepaired)]
        }

        return []
    }

    private func parseKeyValuePairs(_ input: String, separator: Character) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        var pairs: [String] = []
        var current = ""
        var inString = false
        var quote: Character = "\""
        var escaped = false
        var depth = 0

        for ch in input {
            if inString {
                current.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == quote {
                    inString = false
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inString = true
                    quote = ch
                    current.append(ch)
                } else if ch == "{" || ch == "[" || ch == "(" {
                    depth += 1
                    current.append(ch)
                } else if ch == "}" || ch == "]" || ch == ")" {
                    depth = max(0, depth - 1)
                    current.append(ch)
                } else if ch == "," && depth == 0 {
                    pairs.append(current)
                    current = ""
                } else {
                    current.append(ch)
                }
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pairs.append(current)
        }

        for pair in pairs {
            guard let sepIdx = pair.firstIndex(of: separator) else { continue }
            let rawKey = String(pair[..<sepIdx])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let rawVal = String(pair[pair.index(after: sepIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty else { continue }
            result[rawKey] = coerceScalarOrJSON(rawVal)
        }

        return result
    }

    private func coerceScalarOrJSON(_ raw: String) -> JSONValue {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            return .string(String(trimmed.dropFirst().dropLast()))
        }
        if trimmed.hasPrefix("'") && trimmed.hasSuffix("'") && trimmed.count >= 2 {
            return .string(String(trimmed.dropFirst().dropLast()))
        }
        if trimmed == "true" || trimmed == "True" {
            return .bool(true)
        }
        if trimmed == "false" || trimmed == "False" {
            return .bool(false)
        }
        if trimmed == "null" || trimmed == "None" {
            return .null
        }
        if let intVal = Int(trimmed) {
            return .int(intVal)
        }
        if let doubleVal = Double(trimmed) {
            return .double(doubleVal)
        }
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let parsed = try? JSONValue.parse(from: trimmed) {
            return parsed
        }
        return .string(trimmed)
    }

    private func validateAllowedToolName(_ rawName: String) -> String? {
        if allowedToolNames.contains(rawName) {
            return rawName
        }
        let caseInsensitiveMatches = allowedToolNames.filter {
            $0.caseInsensitiveCompare(rawName) == .orderedSame
        }
        if caseInsensitiveMatches.count == 1 {
            return caseInsensitiveMatches[0]
        }
        return nil
    }
}
