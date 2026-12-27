import Foundation

/// Optimizes and sanitizes JSON Schema tool definitions for small language models (1B-20B).
/// Handles `$ref`/`$defs` resolution with cycle protection, schema noise removal,
/// union simplification, description compaction, and optional tool budget filtering.
public struct ToolSchemaOptimizer: Sendable {
    public static let maxRefExpansionDepth = 8
    public static let defaultCompactToolDescriptionLimit = 220
    public static let defaultCompactPropertyDescriptionLimit = 110
    public static let defaultMaxToolsBudget = 16

    private static let noiseSchemaKeys: Set<String> = [
        "$schema",
        "$id",
        "$defs",
        "definitions",
        "additionalProperties",
        "$comment",
        "examples",
        "default",
        "readOnly",
        "writeOnly",
        "deprecated"
    ]

    private static let dangerousControlTokens: [String] = [
        "<|im_start|>",
        "<|im_end|>",
        "<|endoftext|>",
        "<|eot_id|>",
        "<|start_header_id|>",
        "<|end_header_id|>",
        "<|python_tag|>",
        "<|eom_id|>",
        "<|tool_call>",
        "<tool_call|>",
        "<tool_call>",
        "</tool_call>",
        "<tool_response>",
        "</tool_response>",
        "<|channel|>",
        "<|message|>",
        "<|call|>",
        "<|end|>",
        "[INST]",
        "[/INST]",
        "[TOOL_CALLS]"
    ]

    public init() {}

    /// Optimizes a list of canonical tools according to the selected mode and optional budget.
    public func optimize(
        tools: [CanonicalToolDefinition],
        mode: SLMOptimizationMode,
        toolChoice: CanonicalToolChoice = .auto,
        messages: [CanonicalChatMessage] = [],
        maxToolsBudget: Int = defaultMaxToolsBudget
    ) -> [CanonicalToolDefinition] {
        if case .none = toolChoice {
            return []
        }

        let filteredTools = filterByChoiceAndBudget(
            tools: tools,
            toolChoice: toolChoice,
            messages: messages,
            maxToolsBudget: maxToolsBudget
        )

        guard mode != .raw else {
            return filteredTools
        }

        return filteredTools.map { optimizeSingleTool($0, mode: mode) }
    }

    /// Neutralizes model control tokens inside untrusted tool descriptions or tool outputs
    /// to mitigate MCP tool poisoning and prompt injection when rendered into prompts.
    public static func sanitizeControlTokens(_ input: String) -> String {
        var sanitized = input
        for token in dangerousControlTokens {
            if sanitized.contains(token) {
                let neutralized = token
                    .replacingOccurrences(of: "<", with: "[")
                    .replacingOccurrences(of: ">", with: "]")
                sanitized = sanitized.replacingOccurrences(of: token, with: neutralized)
            }
        }
        return sanitized
    }

    /// Simplifies a single tool definition according to the requested optimization mode.
    public func optimizeSingleTool(
        _ tool: CanonicalToolDefinition,
        mode: SLMOptimizationMode
    ) -> CanonicalToolDefinition {
        let cleanedDescription = cleanDescription(
            tool.function.description,
            maxLength: mode == .minimal ? 80 : Self.defaultCompactToolDescriptionLimit
        )

        let optimizedParameters: JSONValue?
        if let rawParams = tool.function.parameters {
            let defs = extractDefinitions(from: rawParams)
            optimizedParameters = simplifySchemaNode(
                rawParams,
                definitions: defs,
                visitedRefs: [],
                depth: 0,
                mode: mode,
                isRoot: true
            )
        } else {
            optimizedParameters = .object([
                "type": .string("object"),
                "properties": .object([:])
            ])
        }

        return CanonicalToolDefinition(
            type: tool.type,
            function: CanonicalToolFunction(
                name: tool.function.name,
                description: cleanedDescription,
                parameters: optimizedParameters
            )
        )
    }

    private func filterByChoiceAndBudget(
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice,
        messages: [CanonicalChatMessage],
        maxToolsBudget: Int
    ) -> [CanonicalToolDefinition] {
        if case .specific(let targetName) = toolChoice {
            let exact = tools.filter { $0.function.name == targetName }
            if !exact.isEmpty {
                return exact
            }
            let caseInsensitive = tools.filter { $0.function.name.caseInsensitiveCompare(targetName) == .orderedSame }
            if !caseInsensitive.isEmpty {
                return caseInsensitive
            }
            return tools
        }

        guard maxToolsBudget > 0, tools.count > maxToolsBudget else {
            return tools
        }

        let usedToolNames = Set(
            messages.compactMap { $0.toolCalls }.flatMap { $0 }.map { $0.name.lowercased() }
        )
        let recentText = messages.suffix(4).compactMap(\.content).joined(separator: " ").lowercased()
        let queryTokens = tokenizeForRelevance(recentText)

        let scored = tools.enumerated().map { index, tool -> (index: Int, score: Int, tool: CanonicalToolDefinition) in
            let nameLower = tool.function.name.lowercased()
            let descLower = (tool.function.description ?? "").lowercased()
            var score = 0

            if usedToolNames.contains(nameLower) {
                score += 100
            }

            let nameParts = tokenizeForRelevance(nameLower)
            for part in nameParts where queryTokens.contains(part) {
                score += 20
            }

            if !queryTokens.isEmpty {
                let descTokens = tokenizeForRelevance(descLower)
                let overlap = queryTokens.intersection(descTokens).count
                score += overlap * 3
            }

            return (index: index, score: score, tool: tool)
        }

        let topSelected = scored
            .sorted {
                if $0.score != $1.score {
                    return $0.score > $1.score
                }
                return $0.index < $1.index
            }
            .prefix(maxToolsBudget)
            .sorted { $0.index < $1.index }
            .map(\.tool)

        return topSelected
    }

    private func tokenizeForRelevance(_ text: String) -> Set<String> {
        let separators = CharacterSet.alphanumerics.inverted
        let parts = text.components(separatedBy: separators).filter { $0.count >= 2 }
        return Set(parts)
    }

    private func extractDefinitions(from root: JSONValue) -> [String: JSONValue] {
        var defs: [String: JSONValue] = [:]
        guard let obj = root.objectValue else { return defs }

        if let dollarDefs = obj["$defs"]?.objectValue {
            for (k, v) in dollarDefs {
                defs["#/$defs/\(k)"] = v
                defs[k] = v
            }
        }
        if let legacyDefs = obj["definitions"]?.objectValue {
            for (k, v) in legacyDefs {
                defs["#/definitions/\(k)"] = v
                defs[k] = v
            }
        }
        return defs
    }

    private func simplifySchemaNode(
        _ node: JSONValue,
        definitions: [String: JSONValue],
        visitedRefs: Set<String>,
        depth: Int,
        mode: SLMOptimizationMode,
        isRoot: Bool
    ) -> JSONValue {
        guard depth <= Self.maxRefExpansionDepth else {
            return .object(["type": .string("object")])
        }

        guard case .object(let dict) = node else {
            return node
        }

        // Resolve $ref with cycle detection.
        if let ref = dict["$ref"]?.stringValue {
            if visitedRefs.contains(ref) {
                return .object(["type": .string("object")])
            }
            let refKey = ref.split(separator: "/").last.map(String.init)
            if let resolved = definitions[ref] ?? (refKey.flatMap { definitions[$0] }) {
                var nextVisited = visitedRefs
                nextVisited.insert(ref)
                return simplifySchemaNode(
                    resolved,
                    definitions: definitions,
                    visitedRefs: nextVisited,
                    depth: depth + 1,
                    mode: mode,
                    isRoot: isRoot
                )
            }
        }

        // Flatten nullable unions (`anyOf` / `oneOf` containing `null`) common in Pydantic/Zod schemas.
        if let unionOptions = (dict["anyOf"] ?? dict["oneOf"])?.arrayValue {
            let nonNull = unionOptions.filter { option in
                option.objectValue?["type"]?.stringValue != "null"
            }
            if nonNull.count == 1, let single = nonNull.first {
                var merged = simplifySchemaNode(
                    single,
                    definitions: definitions,
                    visitedRefs: visitedRefs,
                    depth: depth + 1,
                    mode: mode,
                    isRoot: isRoot
                )
                if case .object(var mergedDict) = merged,
                   let parentDesc = dict["description"]?.stringValue,
                   mergedDict["description"] == nil,
                   mode != .minimal {
                    if let cleaned = cleanDescription(parentDesc, maxLength: Self.defaultCompactPropertyDescriptionLimit) {
                        mergedDict["description"] = .string(cleaned)
                    }
                    merged = .object(mergedDict)
                }
                return merged
            }
        }

        var result: [String: JSONValue] = [:]

        for (key, value) in dict {
            if Self.noiseSchemaKeys.contains(key) {
                continue
            }

            if key == "title" && !isRoot {
                continue
            }

            if key == "description" {
                if mode == .minimal && !isRoot {
                    continue
                }
                let limit = isRoot ? Self.defaultCompactToolDescriptionLimit : Self.defaultCompactPropertyDescriptionLimit
                if let text = value.stringValue, let cleaned = cleanDescription(text, maxLength: limit) {
                    result[key] = .string(cleaned)
                }
                continue
            }

            if key == "properties", case .object(let props) = value {
                var simplifiedProps: [String: JSONValue] = [:]
                for (propName, propSchema) in props {
                    simplifiedProps[propName] = simplifySchemaNode(
                        propSchema,
                        definitions: definitions,
                        visitedRefs: visitedRefs,
                        depth: depth + 1,
                        mode: mode,
                        isRoot: false
                    )
                }
                result[key] = .object(simplifiedProps)
                continue
            }

            if key == "items" {
                result[key] = simplifySchemaNode(
                    value,
                    definitions: definitions,
                    visitedRefs: visitedRefs,
                    depth: depth + 1,
                    mode: mode,
                    isRoot: false
                )
                continue
            }

            result[key] = value
        }

        if isRoot && result["type"] == nil {
            result["type"] = .string("object")
        }

        return .object(result)
    }

    private func cleanDescription(_ text: String?, maxLength: Int) -> String? {
        guard let text = text else { return nil }
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let sanitized = Self.sanitizeControlTokens(collapsed)
        guard !sanitized.isEmpty else { return nil }

        if sanitized.count <= maxLength {
            return sanitized
        }
        let prefix = sanitized.prefix(max(1, maxLength - 3))
        return "\(prefix)..."
    }
}
