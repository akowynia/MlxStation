import Foundation

/// Deterministic, non-backtracking JSON repair utility designed for malformed
/// tool-call payloads emitted by 1B-20B language models.
public struct JSONRepairEngine: Sendable {
    public static let maxInputBytes = 262_144 // 256 KB safety cap

    public struct RepairResult: Sendable, Equatable {
        public let value: JSONValue
        public let jsonString: String
        public let wasRepaired: Bool
        public let appliedRules: [String]

        public init(
            value: JSONValue,
            jsonString: String,
            wasRepaired: Bool,
            appliedRules: [String] = []
        ) {
            self.value = value
            self.jsonString = jsonString
            self.wasRepaired = wasRepaired
            self.appliedRules = appliedRules
        }
    }

    public init() {}

    /// Attempts to parse raw text as a JSON object, applying progressive structural repairs if needed.
    public func repairAndParseObject(from raw: String) -> RepairResult? {
        guard raw.utf8.count <= Self.maxInputBytes else { return nil }
        let fenceResult = stripMarkdownFences(raw)
        let stripped = fenceResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }

        var rules: [String] = []
        if fenceResult.didStrip {
            appendRule("strip_markdown_fences", to: &rules)
        }

        // Fast path: already valid JSON object
        if let parsed = try? JSONValue.parse(from: stripped), case .object = parsed {
            return RepairResult(
                value: parsed,
                jsonString: parsed.jsonString(prettyPrinted: false),
                wasRepaired: fenceResult.didStrip,
                appliedRules: rules
            )
        }

        // Extract from first '{' if preceded by stray text
        let candidate: String
        if let firstBrace = stripped.firstIndex(of: "{") {
            candidate = String(stripped[firstBrace...])
            if candidate != stripped {
                appendRule("trim_leading_prose", to: &rules)
            }
        } else {
            candidate = stripped
        }

        if let parsed = try? JSONValue.parse(from: candidate), case .object = parsed {
            return RepairResult(
                value: parsed,
                jsonString: parsed.jsonString(prettyPrinted: false),
                wasRepaired: !rules.isEmpty,
                appliedRules: rules
            )
        }

        let repairedResult = repairJSONText(candidate)
        for rule in repairedResult.rules {
            appendRule(rule, to: &rules)
        }
        if let parsed = try? JSONValue.parse(from: repairedResult.text), case .object = parsed {
            return RepairResult(
                value: parsed,
                jsonString: parsed.jsonString(prettyPrinted: false),
                wasRepaired: true,
                appliedRules: rules
            )
        }

        return nil
    }

    /// Attempts to parse raw text as either a JSON array of objects or a single JSON object.
    public func repairAndParseObjects(from raw: String) -> [RepairResult] {
        guard raw.utf8.count <= Self.maxInputBytes else { return [] }
        let fenceResult = stripMarkdownFences(raw)
        let stripped = fenceResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return [] }

        var baseRules: [String] = []
        if fenceResult.didStrip {
            appendRule("strip_markdown_fences", to: &baseRules)
        }

        if let parsed = try? JSONValue.parse(from: stripped) {
            switch parsed {
            case .object:
                return [RepairResult(
                    value: parsed,
                    jsonString: parsed.jsonString(),
                    wasRepaired: fenceResult.didStrip,
                    appliedRules: baseRules
                )]
            case .array(let items):
                return items.compactMap { item in
                    guard case .object = item else { return nil }
                    return RepairResult(
                        value: item,
                        jsonString: item.jsonString(),
                        wasRepaired: fenceResult.didStrip,
                        appliedRules: baseRules
                    )
                }
            default:
                break
            }
        }

        let repairedResult = repairJSONText(stripped)
        var repairedRules = baseRules
        for rule in repairedResult.rules {
            appendRule(rule, to: &repairedRules)
        }
        if let parsed = try? JSONValue.parse(from: repairedResult.text) {
            switch parsed {
            case .object:
                return [RepairResult(
                    value: parsed,
                    jsonString: parsed.jsonString(),
                    wasRepaired: true,
                    appliedRules: repairedRules
                )]
            case .array(let items):
                return items.compactMap { item in
                    guard case .object = item else { return nil }
                    return RepairResult(
                        value: item,
                        jsonString: item.jsonString(),
                        wasRepaired: true,
                        appliedRules: repairedRules
                    )
                }
            default:
                break
            }
        }

        // Fallback: extract multiple concatenated JSON objects `{...}\n{...}`
        let fragments = splitTopLevelJSONObjects(stripped)
        if fragments.count > 1 {
            return fragments.compactMap { fragment -> RepairResult? in
                guard let single = repairAndParseObject(from: fragment) else { return nil }
                var combined = baseRules
                appendRule("split_concatenated_objects", to: &combined)
                for rule in single.appliedRules {
                    appendRule(rule, to: &combined)
                }
                return RepairResult(
                    value: single.value,
                    jsonString: single.jsonString,
                    wasRepaired: true,
                    appliedRules: combined
                )
            }
        }

        if let single = repairAndParseObject(from: stripped) {
            var combined = baseRules
            for rule in single.appliedRules {
                appendRule(rule, to: &combined)
            }
            return [RepairResult(
                value: single.value,
                jsonString: single.jsonString,
                wasRepaired: single.wasRepaired || fenceResult.didStrip,
                appliedRules: combined
            )]
        }
        return []
    }

    private func appendRule(_ rule: String, to rules: inout [String]) {
        if !rules.contains(rule) {
            rules.append(rule)
        }
    }

    private func stripMarkdownFences(_ text: String) -> (text: String, didStrip: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fenceStart = trimmed.range(of: "```") else { return (trimmed, false) }

        let firstBrace = trimmed.firstIndex(of: "{")
        let firstBracket = trimmed.firstIndex(of: "[")
        if let brace = firstBrace, brace < fenceStart.lowerBound {
            return (trimmed, false)
        }
        if let bracket = firstBracket, bracket < fenceStart.lowerBound {
            return (trimmed, false)
        }

        var bodyStart = fenceStart.upperBound
        if let newlineRange = trimmed.range(of: "\n", range: bodyStart..<trimmed.endIndex) {
            bodyStart = newlineRange.upperBound
        } else {
            return (trimmed, false)
        }

        let afterOpen = trimmed[bodyStart...]
        if let fenceEnd = afterOpen.range(of: "```") {
            return (String(afterOpen[..<fenceEnd.lowerBound]), true)
        }
        return (String(afterOpen), true)
    }

    private func splitTopLevelJSONObjects(_ text: String) -> [String] {
        var results: [String] = []
        var depth = 0
        var inString = false
        var quoteChar: Character = "\""
        var escaped = false
        var startIndex: String.Index?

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
                } else if ch == "{" {
                    if depth == 0 {
                        startIndex = idx
                    }
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0, let start = startIndex {
                        results.append(String(text[start...idx]))
                        startIndex = nil
                    } else if depth < 0 {
                        depth = 0
                    }
                }
            }
            idx = text.index(after: idx)
        }

        if depth > 0, let start = startIndex {
            results.append(String(text[start...]))
        }
        return results
    }

    /// Character-level deterministic repair:
    /// 1. Converts single-quoted keys/values to double quotes.
    /// 2. Escapes raw newlines/tabs and unescaped inner double quotes inside string literals.
    /// 3. Replaces Python literals (`True`, `False`, `None`) outside strings.
    /// 4. Removes trailing commas before `}` or `]`.
    /// 5. Auto-closes open strings and unbalanced `{` / `[` brackets.
    private func repairJSONText(_ input: String) -> (text: String, rules: [String]) {
        let chars = Array(input)
        var output = String()
        output.reserveCapacity(chars.count + 16)
        var rules: [String] = []

        var stack: [Character] = []
        var inString = false
        var openingQuote: Character = "\""
        var escaped = false
        var i = 0

        while i < chars.count {
            let ch = chars[i]

            if inString {
                if escaped {
                    // Preserve valid JSON escape sequences; double-escape invalid ones like `\d`
                    let validEscapes: Set<Character> = ["\"", "\\", "/", "b", "f", "n", "r", "t", "u"]
                    if !validEscapes.contains(ch) {
                        output.append("\\")
                        appendRule("escape_invalid_backslash", to: &rules)
                    }
                    output.append(ch)
                    escaped = false
                    i += 1
                    continue
                }

                if ch == "\\" {
                    output.append("\\")
                    escaped = true
                    i += 1
                    continue
                }

                if ch == "\n" {
                    output.append("\\n")
                    appendRule("escape_control_chars", to: &rules)
                    i += 1
                    continue
                }
                if ch == "\r" {
                    output.append("\\r")
                    appendRule("escape_control_chars", to: &rules)
                    i += 1
                    continue
                }
                if ch == "\t" {
                    output.append("\\t")
                    appendRule("escape_control_chars", to: &rules)
                    i += 1
                    continue
                }

                if ch == openingQuote {
                    if openingQuote == "\"" && isLikelyUnescapedInnerQuote(chars: chars, quoteIndex: i) {
                        output.append("\\\"")
                        appendRule("escape_inner_quotes", to: &rules)
                        i += 1
                        continue
                    }
                    output.append("\"")
                    inString = false
                    i += 1
                    continue
                }

                if ch == "\"" && openingQuote == "'" {
                    output.append("\\\"")
                    appendRule("escape_inner_quotes", to: &rules)
                    i += 1
                    continue
                }

                output.append(ch)
                i += 1
                continue
            }

            // Outside string literal
            if ch == "\"" || ch == "'" {
                if ch == "'" {
                    appendRule("single_to_double_quotes", to: &rules)
                }
                inString = true
                openingQuote = ch
                output.append("\"")
                i += 1
                continue
            }

            if ch == "{" || ch == "[" {
                stack.append(ch)
                output.append(ch)
                i += 1
                continue
            }

            if ch == "}" || ch == "]" {
                if removeTrailingCommaIfPresent(&output) {
                    appendRule("remove_trailing_comma", to: &rules)
                }
                let expectedOpen: Character = (ch == "}") ? "{" : "["
                if let last = stack.last, last == expectedOpen {
                    stack.removeLast()
                    output.append(ch)
                } else {
                    appendRule("close_unbalanced_brackets", to: &rules)
                }
                i += 1
                continue
            }

            // Replace Python literals outside strings: True / False / None
            if ch == "T" && matchesKeyword(chars, at: i, keyword: ["T", "r", "u", "e"]) {
                output.append("true")
                appendRule("python_literals", to: &rules)
                i += 4
                continue
            }
            if ch == "F" && matchesKeyword(chars, at: i, keyword: ["F", "a", "l", "s", "e"]) {
                output.append("false")
                appendRule("python_literals", to: &rules)
                i += 5
                continue
            }
            if ch == "N" && matchesKeyword(chars, at: i, keyword: ["N", "o", "n", "e"]) {
                output.append("null")
                appendRule("python_literals", to: &rules)
                i += 4
                continue
            }

            output.append(ch)
            i += 1
        }

        if inString {
            if escaped {
                output.append("\\")
                appendRule("escape_invalid_backslash", to: &rules)
            }
            output.append("\"")
            appendRule("close_unterminated_string", to: &rules)
        }

        if removeTrailingCommaIfPresent(&output) {
            appendRule("remove_trailing_comma", to: &rules)
        }

        if !stack.isEmpty {
            appendRule("close_unbalanced_brackets", to: &rules)
        }
        while let open = stack.popLast() {
            output.append(open == "{" ? "}" : "]")
        }

        return (output, rules)
    }

    private func isLikelyUnescapedInnerQuote(chars: [Character], quoteIndex: Int) -> Bool {
        var j = quoteIndex + 1
        while j < chars.count && (chars[j] == " " || chars[j] == "\t" || chars[j] == "\n" || chars[j] == "\r") {
            j += 1
        }
        guard j < chars.count else {
            return false // End of input could be closing quote before EOF truncation
        }
        let next = chars[j]
        // In valid JSON, a closing quote is followed by :, ,, }, or ]
        return !(next == ":" || next == "," || next == "}" || next == "]")
    }

    private func matchesKeyword(_ chars: [Character], at index: Int, keyword: [Character]) -> Bool {
        guard index + keyword.count <= chars.count else { return false }
        if index > 0 && (chars[index - 1].isLetter || chars[index - 1].isNumber || chars[index - 1] == "_") {
            return false
        }
        for offset in 0..<keyword.count {
            if chars[index + offset] != keyword[offset] {
                return false
            }
        }
        let after = index + keyword.count
        if after < chars.count && (chars[after].isLetter || chars[after].isNumber || chars[after] == "_") {
            return false
        }
        return true
    }

    @discardableResult
    private func removeTrailingCommaIfPresent(_ output: inout String) -> Bool {
        var trimmedCount = 0
        for ch in output.reversed() {
            if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" {
                trimmedCount += 1
            } else if ch == "," {
                output.removeLast(trimmedCount + 1)
                return true
            } else {
                return false
            }
        }
        return false
    }
}
