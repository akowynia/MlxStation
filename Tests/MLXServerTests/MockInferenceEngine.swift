import Foundation
import MLXInference

final class MockInferenceEngine: InferenceEngine, @unchecked Sendable {
    let engineType: EngineType
    private(set) var status: EngineStatus = .idle
    private(set) var loadModelCalledWith: (URL, ModelConfiguration)?
    private(set) var abortGenerationCalled = false
    private(set) var lastPrompt: String?
    private(set) var lastMessages: [IPCMessage]?
    private(set) var lastTools: [CanonicalToolDefinition]?
    var tokensToEmit: [GenerationToken]
    var delayNanoseconds: UInt64 = 0

    init(
        engineType: EngineType = .nativeSwift,
        tokensToEmit: [GenerationToken] = [
            GenerationToken(text: "Hello", tokenIndex: 0, isFirstToken: true, ttftMs: 15.0),
            GenerationToken(text: " world", tokenIndex: 1, isFirstToken: false),
            GenerationToken(text: "!", tokenIndex: 2, isFirstToken: false, isFinished: true)
        ]
    ) {
        self.engineType = engineType
        self.tokensToEmit = tokensToEmit
    }

    func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws {
        self.loadModelCalledWith = (localURL, configuration)
        self.status = .ready(modelId: configuration.modelId)
    }

    func generate(prompt: String, parameters: GenerationParameters) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: nil, tools: nil, parameters: parameters)
    }

    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        self.lastPrompt = prompt
        self.lastMessages = messages
        self.lastTools = tools
        let tokens = self.tokensToEmit
        let delay = self.delayNanoseconds
        return AsyncThrowingStream { continuation in
            Task {
                for token in tokens {
                    if delay > 0 {
                        try? await Task.sleep(nanoseconds: delay)
                    }
                    continuation.yield(token)
                }
                continuation.finish()
            }
        }
    }

    func unloadModel() async throws {
        self.status = .idle
    }

    func abortGeneration() async {
        self.abortGenerationCalled = true
    }
}
