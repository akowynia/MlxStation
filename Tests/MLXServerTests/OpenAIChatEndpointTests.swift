import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("OpenAI Chat Endpoint Tests")
struct OpenAIChatEndpointTests {

    private func makeTestServer(mockEngine: MockInferenceEngine? = nil) async throws -> (APIServer, MLXDaemon, MockInferenceEngine) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let engine = mockEngine ?? MockInferenceEngine()

        // Register a test model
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

    @Test func testListModelsEndpoint() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let response = try await client.execute(uri: "/v1/models", method: .get)
            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "application/json")

            let responseDTO = try JSONDecoder().decode(OpenAIModelsResponse.self, from: response.body)
            #expect(responseDTO.object == "list")
            #expect(!responseDTO.data.isEmpty)

            let modelIds = responseDTO.data.map(\.id)
            #expect(modelIds.contains("mlx-community/Qwen2.5-Coder-32B-Instruct-4bit"))
            #expect(modelIds.count == 1)
        }

        await daemon.shutdown()
    }

    @Test func testChatCompletionsNonStreaming() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        let requestDTO = ChatCompletionRequest(
            model: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            messages: [
                ChatMessage(role: "user", content: "Say hello")
            ],
            stream: false
        )
        let bodyData = try JSONEncoder().encode(requestDTO)

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(data: bodyData)
            )

            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "application/json")

            let chatResponse = try JSONDecoder().decode(ChatCompletionResponse.self, from: response.body)
            #expect(chatResponse.choices.count == 1)
            #expect(chatResponse.choices[0].message.role == "assistant")
            #expect(chatResponse.choices[0].message.content == "Hello world!")
            #expect(chatResponse.usage.completionTokens == 3)
            #expect(chatResponse.usage.totalTokens > 3)
        }

        await daemon.shutdown()
    }

    @Test func testChatCompletionsStreamingSSEFormat() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        let requestDTO = ChatCompletionRequest(
            model: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            messages: [
                ChatMessage(role: "user", content: "Stream test")
            ],
            stream: true
        )
        let bodyData = try JSONEncoder().encode(requestDTO)

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(data: bodyData)
            )

            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "text/event-stream")

            let rawBody = String(buffer: response.body)
            #expect(rawBody.contains("data: "))
            #expect(rawBody.contains(SSEStreamWriter.doneMessage))

            // Check that chunks contain valid JSON
            let lines = rawBody.components(separatedBy: "\n\n").filter { !$0.isEmpty }
            var foundDone = false
            var chunkCount = 0

            for line in lines {
                if line == "data: [DONE]" {
                    foundDone = true
                    continue
                }
                if line.hasPrefix("data: ") {
                    let jsonPart = String(line.dropFirst(6))
                    let chunk = try JSONDecoder().decode(ChatCompletionChunk.self, from: Data(jsonPart.utf8))
                    #expect(chunk.object == "chat.completion.chunk")
                    #expect(chunk.choices.count == 1)
                    chunkCount += 1
                }
            }

            #expect(foundDone == true)
            #expect(chunkCount == 3)
        }

        await daemon.shutdown()
    }

    @Test func testCORSOptionsPreflight() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[HTTPField.Name("Origin")!] = "http://localhost:3000"
            let response = try await client.execute(uri: "/v1/chat/completions", method: .options, headers: headers)
            #expect(response.status == .noContent)
            #expect(response.headers[.accessControlAllowOrigin] == "http://localhost:3000")
            #expect(response.headers[.accessControlAllowMethods] != nil)
            #expect(response.headers[HTTPField.Name("Vary")!] == "Origin")
        }

        await daemon.shutdown()
    }
}
