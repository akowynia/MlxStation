import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
@testable import MLXServer

final class MockEmbeddingEngine: EmbeddingEngine, @unchecked Sendable {
    var currentModelId: String? = nil
    var callCount = 0

    func loadModel(from localURL: URL, modelId: String) async throws {
        currentModelId = modelId
    }

    func embed(texts: [String], modelURL: URL, modelId: String) async throws -> EmbeddingVectorResult {
        callCount += 1
        currentModelId = modelId
        let vectors = texts.enumerated().map { idx, _ in
            [Float(idx + 1) * 0.25, 0.5, 0.75]
        }
        return EmbeddingVectorResult(embeddings: vectors, promptTokens: texts.count * 4)
    }

    func unloadModel() async {
        currentModelId = nil
    }
}

@Suite("AI Extensions Endpoints Tests (Embeddings, Reasoning, FIM, VLM)")
struct AIExtensionsEndpointTests {

    private func makeServer(
        tokensToEmit: [GenerationToken]? = nil,
        embeddingEngine: (any EmbeddingEngine)? = nil
    ) async throws -> (APIServer, MLXDaemon, MockInferenceEngine, URL) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let poolDir = FileManager.default.temporaryDirectory.appendingPathComponent("mlx_srv_test_\(UUID().uuidString)")
        let modelDir = poolDir.appendingPathComponent("qwen-test")
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        let pool = try await daemon.storagePoolManager.registerPool(
            path: poolDir,
            alias: "TestPool",
            isDefault: true
        )
        try await daemon.volumeRepository.insertModel(
            RegisteredModelRecord(
                id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
                storagePoolId: pool.id,
                relativePath: "qwen-test",
                sizeBytes: 1000,
                quantization: "4bit",
                contextLength: 32768
            )
        )

        let engine = MockInferenceEngine(
            tokensToEmit: tokensToEmit ?? [
                GenerationToken(text: "<think>step 1</think>", tokenIndex: 0, isFirstToken: true, ttftMs: 10.0),
                GenerationToken(text: "Final answer", tokenIndex: 1, isFirstToken: false, isFinished: true)
            ]
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: engine,
            embeddingEngine: embeddingEngine ?? MockEmbeddingEngine()
        )
        return (server, daemon, engine, poolDir)
    }

    @Test func testEmbeddingsOpenAIAndOllamaEndpoints() async throws {
        let mockEmbed = MockEmbeddingEngine()
        let (server, daemon, _, poolDir) = try await makeServer(embeddingEngine: mockEmbed)
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            // OpenAI /v1/embeddings (float)
            let oaiBody = #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","input":["hello","world"]}"#
            let oaiResp = try await client.execute(
                uri: "/v1/embeddings",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: oaiBody)
            )
            #expect(oaiResp.status == .ok)
            let parsedOAI = try JSONDecoder().decode(OpenAIEmbeddingResponse.self, from: oaiResp.body)
            #expect(parsedOAI.data.count == 2)
            #expect(parsedOAI.usage.promptTokens == 8)

            // OpenAI /v1/embeddings (base64 + dimensions)
            let b64Body = #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","input":"hi","encoding_format":"base64","dimensions":2}"#
            let b64Resp = try await client.execute(
                uri: "/v1/embeddings",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: b64Body)
            )
            #expect(b64Resp.status == .ok)
            let parsedB64 = try JSONDecoder().decode(OpenAIEmbeddingResponse.self, from: b64Resp.body)
            if case .base64(let encoded) = parsedB64.data[0].embedding {
                let rawData = try #require(Data(base64Encoded: encoded))
                #expect(rawData.count == 2 * MemoryLayout<Float32>.size)
            } else {
                Issue.record("Expected base64 embedding payload")
            }

            // Ollama /api/embed
            let embedResp = try await client.execute(
                uri: "/api/embed",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","input":"test"}"#)
            )
            #expect(embedResp.status == .ok)
            let parsedEmbed = try JSONDecoder().decode(OllamaEmbedResponse.self, from: embedResp.body)
            #expect(parsedEmbed.embeddings.count == 1)

            // Ollama /api/embeddings
            let legacyResp = try await client.execute(
                uri: "/api/embeddings",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","prompt":"legacy"}"#)
            )
            #expect(legacyResp.status == .ok)
            let parsedLegacy = try JSONDecoder().decode(OllamaLegacyEmbeddingResponse.self, from: legacyResp.body)
            #expect(parsedLegacy.embedding.count == 3)

            // Missing model -> 404
            let notFoundResp = try await client.execute(
                uri: "/v1/embeddings",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"nonexistent/embed-model","input":"test"}"#)
            )
            #expect(notFoundResp.status == .notFound)
        }

        await daemon.shutdown()
    }

    @Test func testReasoningPropagationAcrossOpenAIAnthropicAndOllama() async throws {
        let (server, daemon, _, poolDir) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            // OpenAI non-streaming
            let oaiResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"think"}],"stream":false}"#)
            )
            #expect(oaiResp.status == .ok)
            let parsedOAI = try JSONDecoder().decode(ChatCompletionResponse.self, from: oaiResp.body)
            #expect(parsedOAI.choices[0].message.reasoningContent == "step 1")
            #expect(parsedOAI.choices[0].message.content == "Final answer")

            // OpenAI streaming SSE includes reasoning_content
            let oaiStreamResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"think"}],"stream":true}"#)
            )
            #expect(oaiStreamResp.status == .ok)
            let streamText = String(buffer: oaiStreamResp.body)
            #expect(streamText.contains("reasoning_content"))
            #expect(streamText.contains("step 1"))

            // Anthropic non-streaming & streaming include thinking block
            let antResp = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"think"}],"max_tokens":128,"stream":false}"#)
            )
            #expect(antResp.status == .ok)
            let parsedAnt = try JSONDecoder().decode(AnthropicMessageResponse.self, from: antResp.body)
            #expect(parsedAnt.content.contains(where: { $0.type == "thinking" && $0.thinking == "step 1" }))
            #expect(parsedAnt.content.contains(where: { $0.type == "text" && $0.text == "Final answer" }))

            let antStreamResp = try await client.execute(
                uri: "/v1/messages",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"think"}],"max_tokens":128,"stream":true}"#)
            )
            #expect(antStreamResp.status == .ok)
            let antStreamText = String(buffer: antStreamResp.body)
            #expect(antStreamText.contains("thinking_delta"))

            // Ollama chat non-streaming includes thinking
            let ollamaResp = try await client.execute(
                uri: "/api/chat",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"think"}],"stream":false}"#)
            )
            #expect(ollamaResp.status == .ok)
            let parsedOllama = try JSONDecoder().decode(OllamaResponse.self, from: ollamaResp.body)
            #expect(parsedOllama.message?.thinking == "step 1")
            #expect(parsedOllama.message?.content == "Final answer")
        }

        await daemon.shutdown()
    }

    @Test func testLegacyCompletionsFIMAndResponseFormatJSONRepair() async throws {
        let tokens = [
            GenerationToken(text: "```json\n{\"status\": \"ok\",}\n```", tokenIndex: 0, isFirstToken: true, isFinished: true)
        ]
        let (server, daemon, engine, poolDir) = try await makeServer(tokensToEmit: tokens)
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            // FIM /v1/completions
            let fimResp = try await client.execute(
                uri: "/v1/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","prompt":"func add(a: Int, ","suffix":"-> Int { a + b }","stream":false}"#)
            )
            #expect(fimResp.status == .ok)
            let parsedFIM = try JSONDecoder().decode(LegacyCompletionResponse.self, from: fimResp.body)
            #expect(parsedFIM.object == "text_completion")
            #expect(engine.lastPrompt?.contains("<|fim_prefix|>") == true)
            #expect(engine.lastPrompt?.contains("<|fim_suffix|>") == true)

            // Structured response_format json_object repairs trailing comma & strips markdown fences
            let jsonResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":"status"}],"response_format":{"type":"json_object"},"stream":false}"#)
            )
            #expect(jsonResp.status == .ok)
            let parsedJSON = try JSONDecoder().decode(ChatCompletionResponse.self, from: jsonResp.body)
            #expect(parsedJSON.choices[0].message.content == "{\"status\":\"ok\"}")
        }

        await daemon.shutdown()
    }

    @Test func testImageAttachmentSecurityLimitsAndSSRFRejection() async throws {
        let (server, daemon, _, poolDir) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let ssrfPayload = #"{"model":"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit","messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"file:///etc/passwd"}}]}]}"#
            let ssrfResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: ssrfPayload)
            )
            #expect(ssrfResp.status != .ok)

            // Reject > 4 images
            let pngBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]
            let b64 = Data(pngBytes).base64EncodedString()
            let part = "{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:image/png;base64,\(b64)\"}}"
            let fiveParts = Array(repeating: part, count: 5).joined(separator: ",")
            let fiveImagesBody = "{\"model\":\"gpt-4o\",\"messages\":[{\"role\":\"user\",\"content\":[\(fiveParts)]}]}"
            let limitResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: fiveImagesBody)
            )
            #expect(limitResp.status == .badRequest)
        }

        await daemon.shutdown()
    }
}
