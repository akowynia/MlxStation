import Foundation
import MLXCore
import MLXInference

/// Prepared request context produced by the SLM Tool Bridge for any inbound API protocol.
public struct PreparedToolBridge: Sendable {
    public let ipcMessages: [IPCMessage]
    public let nativeTools: [CanonicalToolDefinition]?
    public let fallbackPrompt: String
    public let compiledPrompt: String
    public let usedPromptBridge: Bool
    public let activeTools: [CanonicalToolDefinition]
    public let toolChoice: CanonicalToolChoice
    public let profile: ModelToolProfile

    public init(
        ipcMessages: [IPCMessage],
        nativeTools: [CanonicalToolDefinition]?,
        fallbackPrompt: String,
        activeTools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice,
        profile: ModelToolProfile,
        usedPromptBridge: Bool = false,
        compiledPrompt: String? = nil
    ) {
        self.ipcMessages = ipcMessages
        self.nativeTools = nativeTools
        self.fallbackPrompt = fallbackPrompt
        self.usedPromptBridge = usedPromptBridge
        if let compiledPrompt {
            self.compiledPrompt = compiledPrompt
        } else if let nativeTools, !nativeTools.isEmpty {
            let names = nativeTools.map(\.function.name).joined(separator: ", ")
            self.compiledPrompt = "[Native tools: \(names)]\n\(fallbackPrompt)"
        } else {
            self.compiledPrompt = fallbackPrompt
        }
        self.activeTools = activeTools
        self.toolChoice = toolChoice
        self.profile = profile
    }

    /// Creates a fresh streaming output parser scoped exclusively to this request's allowed tools.
    public func makeStreamParser(isolateReasoning: Bool = true) -> ToolCallStreamParser {
        let shouldIsolate = isolateReasoning || (!activeTools.isEmpty && !toolChoice.isDisabled)
        return ToolCallStreamParser(
            allowedTools: activeTools,
            toolChoice: toolChoice,
            isolateReasoning: shouldIsolate
        )
    }

    /// Builds a diagnostic ToolBridgeTrace combining dialect detection, compiled prompt,
    /// parser reasoning/repair snapshots, and optional response_format repair records.
    public func buildToolBridgeTrace(
        parser: ToolCallStreamParser,
        extraRepairs: [ToolBridgeRepairTrace] = []
    ) -> ToolBridgeTrace {
        let snapshot = parser.traceSnapshot()
        let combinedRepairs = snapshot.repairs + extraRepairs
        let reasoning = snapshot.reasoningText.isEmpty ? nil : snapshot.reasoningText
        return ToolBridgeTrace(
            detectedDialect: profile.dialect.rawValue,
            supportsNativeTemplate: profile.supportsNativeToolsTemplate,
            usedPromptBridge: usedPromptBridge,
            compiledPrompt: compiledPrompt,
            reasoningBlock: reasoning,
            detectedTagKinds: snapshot.detectedTagKinds,
            repairs: combinedRepairs,
            hadJSONRepair: combinedRepairs.contains(where: \.wasRepaired)
        )
    }
}

/// Shared coordinator bridging inbound OpenAI/Anthropic/Ollama requests through
/// dialect detection, SLM schema optimization, and prompt/template compilation.
public struct ToolBridgeCoordinator: Sendable {
    private let dialectDetector: ToolDialectDetector
    private let compiler: ToolPromptCompiler

    public init(
        dialectDetector: ToolDialectDetector = ToolDialectDetector(),
        compiler: ToolPromptCompiler = ToolPromptCompiler()
    ) {
        self.dialectDetector = dialectDetector
        self.compiler = compiler
    }

    public func prepare(
        messages: [CanonicalChatMessage],
        tools: [CanonicalToolDefinition],
        toolChoice: CanonicalToolChoice,
        targetModelId: String,
        storagePoolManager: StoragePoolManager,
        optimizationMode: SLMOptimizationMode? = nil
    ) async -> PreparedToolBridge {
        let modelURL = try? await storagePoolManager.resolveModelPath(modelId: targetModelId)
        let profile = dialectDetector.detect(modelURL: modelURL, modelId: targetModelId)

        let compiled = compiler.compile(
            messages: messages,
            tools: tools,
            toolChoice: toolChoice,
            profile: profile,
            optimizationMode: optimizationMode
        )

        let ipcMessages = compiled.messages.map { msg in
            let mappedCalls: [IPCToolCall]? = msg.toolCalls?.map { call in
                IPCToolCall(
                    id: call.id,
                    type: "function",
                    function: IPCToolCallFunction(name: call.name, arguments: call.argumentsJSON)
                )
            }
            return IPCMessage(
                role: msg.role,
                content: msg.content ?? "",
                name: msg.name,
                toolCallId: msg.toolCallId,
                toolCalls: mappedCalls,
                images: msg.images
            )
        }

        return PreparedToolBridge(
            ipcMessages: ipcMessages,
            nativeTools: compiled.nativeTools,
            fallbackPrompt: compiled.fallbackPrompt,
            activeTools: compiled.activeTools,
            toolChoice: compiled.toolChoice,
            profile: profile,
            usedPromptBridge: compiled.usedPromptBridge
        )
    }
}
