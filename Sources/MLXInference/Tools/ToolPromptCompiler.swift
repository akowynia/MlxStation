import Foundation

/// Output of compiling canonical messages and tools for a target inference engine and model dialect.
public struct CompiledToolPrompt: Sendable {
    public let messages: [CanonicalChatMessage]
    public let nativeTools: [CanonicalToolDefinition]?
    public let fallbackPrompt: String
    public let activeTools: [CanonicalToolDefinition]
    public let toolChoice: CanonicalToolChoice
    public let usedPromptBridge: Bool

    public init(
        messages: [CanonicalChatMessage],
        nativeTools: [CanonicalToolDefinition]?,
        fallbackPrompt: String,
        activeTools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice,
        usedPromptBridge: Bool
    ) {
        self.messages = messages
        self.nativeTools = nativeTools
        self.fallbackPrompt = fallbackPrompt
        self.activeTools = activeTools
        self.toolChoice = toolChoice
        self.usedPromptBridge = usedPromptBridge
    }
}

/// Compiles canonical chat messages and tool schemas into a model-friendly representation,
/// bridging protocol differences and compensating for missing native tool templates in small models.
public struct ToolPromptCompiler: Sendable {
    private let optimizer: ToolSchemaOptimizer

    public init(optimizer: ToolSchemaOptimizer = ToolSchemaOptimizer()) {
        self.optimizer = optimizer
    }

    /// Compiles messages and tools for the detected model profile.
    public func compile(
        messages: [CanonicalChatMessage],
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice,
        profile: ModelToolProfile,
        optimizationMode: SLMOptimizationMode? = nil,
        maxToolsBudget: Int = ToolSchemaOptimizer.defaultMaxToolsBudget
    ) -> CompiledToolPrompt {
        let effectiveMode = optimizationMode ?? profile.recommendedOptimization
        let optimizedTools = optimizer.optimize(
            tools: tools,
            mode: effectiveMode,
            toolChoice: toolChoice,
            messages: messages,
            maxToolsBudget: maxToolsBudget
        )

        if optimizedTools.isEmpty || toolChoice.isDisabled {
            let normalizedMessages = normalizeMessagesWithoutTools(messages)
            return CompiledToolPrompt(
                messages: normalizedMessages,
                nativeTools: nil,
                fallbackPrompt: renderFallbackChatML(messages: normalizedMessages),
                activeTools: [],
                toolChoice: toolChoice,
                usedPromptBridge: false
            )
        }

        if profile.supportsNativeToolsTemplate && profile.dialect != .promptBridge {
            let preparedMessages = injectToolChoiceDirectiveIfNeeded(
                messages: messages,
                tools: optimizedTools,
                toolChoice: toolChoice
            )
            return CompiledToolPrompt(
                messages: preparedMessages,
                nativeTools: optimizedTools,
                fallbackPrompt: renderFallbackChatML(messages: preparedMessages),
                activeTools: optimizedTools,
                toolChoice: toolChoice,
                usedPromptBridge: false
            )
        }

        // Prompt Bridge mode: inject concise, unambiguous XML+JSON tool instructions for 1B-4B models
        // or models lacking `tools` support in their Jinja chat template.
        let bridgedMessages = buildPromptBridgeMessages(
            messages: messages,
            tools: optimizedTools,
            toolChoice: toolChoice
        )
        return CompiledToolPrompt(
            messages: bridgedMessages,
            nativeTools: nil,
            fallbackPrompt: renderFallbackChatML(messages: bridgedMessages),
            activeTools: optimizedTools,
            toolChoice: toolChoice,
            usedPromptBridge: true
        )
    }

    private func normalizeMessagesWithoutTools(_ messages: [CanonicalChatMessage]) -> [CanonicalChatMessage] {
        messages.map { msg in
            if msg.role == "tool" {
                let toolLabel = msg.name ?? msg.toolCallId ?? "tool"
                let sanitized = ToolSchemaOptimizer.sanitizeControlTokens(msg.content ?? "")
                return CanonicalChatMessage(
                    role: "user",
                    content: "[Tool result from \(toolLabel)]:\n\(sanitized)"
                )
            }
            if msg.role == "assistant", let calls = msg.toolCalls, !calls.isEmpty {
                var parts: [String] = []
                if let text = msg.content, !text.isEmpty {
                    parts.append(text)
                }
                for call in calls {
                    parts.append("<tool_call>{\"name\":\"\(call.name)\",\"arguments\":\(call.argumentsJSON)}</tool_call>")
                }
                return CanonicalChatMessage(role: "assistant", content: parts.joined(separator: "\n"))
            }
            return msg
        }
    }

    private func injectToolChoiceDirectiveIfNeeded(
        messages: [CanonicalChatMessage],
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice
    ) -> [CanonicalChatMessage] {
        let directive: String?
        switch toolChoice {
        case .auto, .none:
            directive = nil
        case .required:
            directive = "IMPORTANT: You MUST call at least one of the provided tools in this turn before answering."
        case .specific(let name):
            let resolvedName = tools.first(where: { $0.function.name.caseInsensitiveCompare(name) == .orderedSame })?.function.name ?? name
            directive = "IMPORTANT: You MUST invoke the tool '\(resolvedName)' with valid JSON arguments in this turn."
        }

        guard let directive else { return messages }
        return prependOrAppendSystemInstruction(directive, to: messages)
    }

    private func buildPromptBridgeMessages(
        messages: [CanonicalChatMessage],
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice
    ) -> [CanonicalChatMessage] {
        let instruction = buildBridgeSystemInstruction(tools: tools, toolChoice: toolChoice)
        var converted: [CanonicalChatMessage] = []

        for msg in messages {
            if msg.role == "assistant", let calls = msg.toolCalls, !calls.isEmpty {
                var parts: [String] = []
                if let content = msg.content, !content.isEmpty {
                    parts.append(content)
                }
                for call in calls {
                    let safeName = ToolSchemaOptimizer.sanitizeControlTokens(call.name)
                    let safeArgs = ToolSchemaOptimizer.sanitizeControlTokens(call.argumentsJSON)
                    parts.append("<tool_call>\n{\"name\": \"\(safeName)\", \"arguments\": \(safeArgs)}\n</tool_call>")
                }
                converted.append(CanonicalChatMessage(role: "assistant", content: parts.joined(separator: "\n")))
            } else if msg.role == "tool" {
                let toolName = ToolSchemaOptimizer.sanitizeControlTokens(msg.name ?? "tool")
                let resultText = ToolSchemaOptimizer.sanitizeControlTokens(msg.content ?? "")
                converted.append(
                    CanonicalChatMessage(
                        role: "user",
                        content: "<tool_response name=\"\(toolName)\">\n\(resultText)\n</tool_response>"
                    )
                )
            } else {
                converted.append(msg)
            }
        }

        return prependOrAppendSystemInstruction(instruction, to: converted)
    }

    private func buildBridgeSystemInstruction(
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice
    ) -> String {
        var lines: [String] = [
            "You have access to the following tools. To call a tool, respond ONLY with a <tool_call> block containing valid JSON with \"name\" and \"arguments\":",
            "<tool_call>",
            "{\"name\": \"tool_name\", \"arguments\": {\"param\": \"value\"}}",
            "</tool_call>",
            ""
        ]

        switch toolChoice {
        case .required:
            lines.append("You MUST invoke an appropriate tool now.")
        case .specific(let target):
            lines.append("You MUST invoke the tool named \"\(ToolSchemaOptimizer.sanitizeControlTokens(target))\" now.")
        case .auto, .none:
            lines.append("Only call a tool when needed; otherwise answer directly in plain text.")
        }

        lines.append("")
        lines.append("Available tools:")

        for tool in tools {
            let safeName = ToolSchemaOptimizer.sanitizeControlTokens(tool.function.name)
            let safeDesc = ToolSchemaOptimizer.sanitizeControlTokens(tool.function.description ?? "")
            let paramsJSON = ToolSchemaOptimizer.sanitizeControlTokens(
                tool.function.parameters?.jsonString(prettyPrinted: false) ?? "{\"type\":\"object\",\"properties\":{}}"
            )
            if safeDesc.isEmpty {
                lines.append("- \(safeName): parameters=\(paramsJSON)")
            } else {
                lines.append("- \(safeName): \(safeDesc) | parameters=\(paramsJSON)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func prependOrAppendSystemInstruction(
        _ instruction: String,
        to messages: [CanonicalChatMessage]
    ) -> [CanonicalChatMessage] {
        var updated = messages
        if let firstIndex = updated.firstIndex(where: { $0.role == "system" }) {
            let existing = updated[firstIndex].content ?? ""
            let combined = existing.isEmpty ? instruction : "\(existing)\n\n\(instruction)"
            updated[firstIndex] = CanonicalChatMessage(
                role: "system",
                content: combined,
                name: updated[firstIndex].name,
                images: updated[firstIndex].images
            )
        } else {
            updated.insert(CanonicalChatMessage(role: "system", content: instruction), at: 0)
        }
        return updated
    }

    private func renderFallbackChatML(messages: [CanonicalChatMessage]) -> String {
        var formatted = ""
        for msg in messages {
            let body = msg.content ?? ""
            formatted += "<|im_start|>\(msg.role)\n\(body)<|im_end|>\n"
        }
        formatted += "<|im_start|>assistant\n"
        return formatted
    }
}
