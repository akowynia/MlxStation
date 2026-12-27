import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Anthropic cache_control & OpenAI cached_tokens Tests")
struct AnthropicCacheControlTests {

    @Test func testAnthropicCacheControlParsingAndUsageFields() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let tokens = [
            GenerationToken(
                text: "Cached reply",
                tokenIndex: 0,
                isFirstToken: true,
                isFinished: true,
                promptTokens: 512,
                completionTokens: 2,
                cachedPromptTokens: 256,
                cacheCreationInputTokens: 256,
                cacheReadInputTokens: 256
            )
        ]
        let engine = MockInferenceEngine(tokensToEmit: tokens)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: engine
        )
        let app = server.buildApplication()

        let requestJSON = """
        {
          "model": "test-model",
          "system": [
            {"type": "text", "text": "You are a helpful assistant.", "cache_control": {"type": "ephemeral"}}
          ],
          "tools": [
            {
              "name": "ping",
              "description": "Ping host",
              "input_schema": {"type": "object", "properties": {}},
              "cache_control": {"type": "ephemeral"}
            }
          ],
          "messages": [
            {
              "role": "user",
              "content": [
                {"type": "text", "text": "Hello", "cache_control": {"type": "ephemeral"}}
              ]
            }
          ],
          "stream": false
        }
        """

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            headers[HTTPField.Name("anthropic-version")!] = "2023-06-01"

            let response = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestJSON)
            )

            #expect(response.status == .ok)
            let decoded = try JSONDecoder().decode(AnthropicMessageResponse.self, from: response.body)
            #expect(decoded.usage.cacheCreationInputTokens == 256)
            #expect(decoded.usage.cacheReadInputTokens == 256)
        }

        await daemon.shutdown()
    }

    @Test func testOpenAIUsageIncludesPromptTokensDetailsCachedTokens() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let tokens = [
            GenerationToken(
                text: "Hello!",
                tokenIndex: 0,
                isFirstToken: true,
                isFinished: true,
                promptTokens: 400,
                completionTokens: 2,
                cachedPromptTokens: 256
            )
        ]
        let engine = MockInferenceEngine(tokensToEmit: tokens)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: engine
        )
        let app = server.buildApplication()

        let requestJSON = """
        {
          "model": "test-model",
          "messages": [{"role": "user", "content": "Hi"}],
          "stream": false
        }
        """

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestJSON)
            )

            #expect(response.status == .ok)
            let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: response.body)
            #expect(decoded.usage.promptTokensDetails?.cachedTokens == 256)
        }

        await daemon.shutdown()
    }
}
