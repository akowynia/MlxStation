import Foundation

public protocol InferenceEngine: Sendable {
    var engineType: EngineType { get }
    var status: EngineStatus { get async }

    func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws
    func generate(
        prompt: String,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error>
    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error>
    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error>
    func unloadModel() async throws
    func abortGeneration() async
    func clearCache() async
}

public extension InferenceEngine {
    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, parameters: parameters)
    }

    func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: messages, parameters: parameters)
    }

    func clearCache() async {}
}
