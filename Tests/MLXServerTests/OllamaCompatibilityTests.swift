import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Ollama Compatibility Tests")
struct OllamaCompatibilityTests {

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
                id: "qwen2.5-coder:latest",
                storagePoolId: pool.id,
                relativePath: "qwen",
                sizeBytes: 524288000,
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

    @Test func testRootAndVersionEndpoints() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let rootResp = try await client.execute(uri: "/", method: .get)
            #expect(rootResp.status == .ok)
            #expect(String(buffer: rootResp.body) == "Ollama is running")

            let versionResp = try await client.execute(uri: "/api/version", method: .get)
            #expect(versionResp.status == .ok)
            #expect(String(buffer: versionResp.body).contains("version"))
        }

        await daemon.shutdown()
    }

    @Test func testTagsEndpoint() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let response = try await client.execute(uri: "/api/tags", method: .get)
            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "application/json")

            let tagsResponse = try JSONDecoder().decode(OllamaTagsResponse.self, from: response.body)
            #expect(tagsResponse.models.count == 1)
            #expect(tagsResponse.models[0].name == "qwen2.5-coder:latest")
            #expect(tagsResponse.models[0].size == 524288000)
            #expect(tagsResponse.models[0].details.family == "qwen2")
        }

        await daemon.shutdown()
    }

    @Test func testShowEndpoint() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        let reqData = try JSONEncoder().encode(OllamaShowRequest(name: "qwen2.5-coder:latest"))

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/api/show",
                method: .post,
                headers: headers,
                body: ByteBuffer(data: reqData)
            )

            #expect(response.status == .ok)
            let showResp = try JSONDecoder().decode(OllamaShowResponse.self, from: response.body)
            #expect(showResp.template.contains("<|im_start|>"))
            #expect(showResp.details.family == "qwen2")
        }

        await daemon.shutdown()
    }

    @Test func testChatNDJSONStreaming() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        let chatReq = OllamaChatRequest(
            model: "qwen2.5-coder:latest",
            messages: [
                OllamaChatMessage(role: "user", content: "Write a swift test")
            ],
            stream: true
        )
        let reqData = try JSONEncoder().encode(chatReq)

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/api/chat",
                method: .post,
                headers: headers,
                body: ByteBuffer(data: reqData)
            )

            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "application/x-ndjson")

            let rawString = String(buffer: response.body)
            let lines = rawString.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

            #expect(lines.count >= 4) // 3 tokens + 1 done packet

            var donePacketFound = false
            for line in lines {
                let packet = try JSONDecoder().decode(OllamaResponse.self, from: Data(line.utf8))
                if packet.done {
                    donePacketFound = true
                    #expect(packet.totalDuration != nil)
                    #expect(packet.evalCount == 3)
                }
            }
            #expect(donePacketFound == true)
        }

        await daemon.shutdown()
    }

    @Test func testGenerateNonStreaming() async throws {
        let (server, daemon, _) = try await makeTestServer()
        let app = server.buildApplication()

        let genReq = OllamaChatRequest(
            model: "qwen2.5-coder:latest",
            prompt: "What is 2+2?",
            stream: false
        )
        let reqData = try JSONEncoder().encode(genReq)

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/api/generate",
                method: .post,
                headers: headers,
                body: ByteBuffer(data: reqData)
            )

            #expect(response.status == .ok)
            let genResp = try JSONDecoder().decode(OllamaResponse.self, from: response.body)
            #expect(genResp.done == true)
            #expect(genResp.response == "Hello world!")
            #expect(genResp.evalCount == 3)
        }

        await daemon.shutdown()
    }
}
