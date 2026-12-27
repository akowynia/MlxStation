import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Anthropic Messages Endpoint Tests")
struct AnthropicChatEndpointTests {

    private func makeTestServer(mockEngine: MockInferenceEngine? = nil) async throws -> (APIServer, MLXDaemon, MockInferenceEngine) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let engine = mockEngine ?? MockInferenceEngine()

        let pool = try await daemon.storagePoolManager.registerPool(
            path: FileManager.default.temporaryDirectory,
            alias: "TestPool",
            isDefault: true
        )
        try await daemon.volumeRepository.insertModel(
            RegisteredModelRecord(
                id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                storagePoolId: pool.id,
                relativePath: "qwen",
                sizeBytes: 1000,
                quantization: "4bit",
                contextLength: 32768
            )
        )

        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: engine
        )
        return (server, daemon, engine)
    }

    @Test func testAnthropicNonStreamingMessages() async throws {
        let (server, _, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let requestBody = """
            {
                "model": "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                "messages": [
                    {
                        "role": "user",
                        "content": "Hi there"
                    }
                ],
                "system": "You are a helpful coding assistant",
                "max_tokens": 100,
                "stream": false
            }
            """

            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            headers[HTTPField.Name("anthropic-version")!] = "2023-06-01"

            let response = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestBody)
            )

            #expect(response.status == .ok)
            #expect(response.headers[.contentType]?.contains("application/json") == true)

            let bodyString = String(buffer: response.body)
            #expect(bodyString.contains("\"type\":\"message\""))
            #expect(bodyString.contains("\"role\":\"assistant\""))
            #expect(bodyString.contains("Hello world!"))
            #expect(bodyString.contains("\"stop_reason\":\"end_turn\""))
            #expect(bodyString.contains("\"usage\""))
        }
    }

    @Test func testAnthropicStreamingMessagesSSE() async throws {
        let (server, _, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let requestBody = """
            {
                "model": "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                "messages": [
                    {
                        "role": "user",
                        "content": "Generate code"
                    }
                ],
                "stream": true
            }
            """

            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            headers[HTTPField.Name("anthropic-version")!] = "2023-06-01"

            let response = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestBody)
            )

            #expect(response.status == .ok)
            #expect(response.headers[.contentType]?.contains("text/event-stream") == true)

            let bodyString = String(buffer: response.body)

            // Verify strict Anthropic event sequence
            #expect(bodyString.contains("event: message_start"))
            #expect(bodyString.contains("event: content_block_start"))
            #expect(bodyString.contains("event: content_block_delta"))
            #expect(bodyString.contains("event: content_block_stop"))
            #expect(bodyString.contains("event: message_delta"))
            #expect(bodyString.contains("event: message_stop"))
            #expect(bodyString.contains("\"type\":\"text_delta\""))
            #expect(bodyString.contains("\"stop_reason\":\"end_turn\""))
        }
    }

    @Test func testAnthropicSystemPromptAsBlocks() async throws {
        let (server, _, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let requestBody = """
            {
                "model": "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                "messages": [
                    {
                        "role": "user",
                        "content": [
                            {"type": "text", "text": "What is 2+2?"}
                        ]
                    }
                ],
                "system": [
                    {"type": "text", "text": "You are a math tutor."}
                ],
                "stream": false
            }
            """

            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            headers[HTTPField.Name("anthropic-version")!] = "2023-06-01"

            let response = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestBody)
            )

            #expect(response.status == .ok)
            let bodyString = String(buffer: response.body)
            #expect(bodyString.contains("Hello world!"))
        }
    }
}

