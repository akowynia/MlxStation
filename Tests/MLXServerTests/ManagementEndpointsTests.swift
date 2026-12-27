import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Management & Telemetry Endpoints Tests")
struct ManagementEndpointsTests {

    private func makeServer(
        mockEngine: MockInferenceEngine? = nil
    ) async throws -> (APIServer, MLXDaemon, URL) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let engine = mockEngine ?? MockInferenceEngine()
        let poolDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_mgmt_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: poolDir, withIntermediateDirectories: true)

        _ = try await daemon.storagePoolManager.registerPool(
            path: poolDir,
            alias: "TestPool",
            isDefault: true
        )

        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: engine
        )
        return (server, daemon, poolDir)
    }

    @Test func testDeleteModelRemovesDiskFilesAndDatabaseRecord() async throws {
        let (server, daemon, poolDir) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        let volumes = try await daemon.storagePoolManager.listVolumes()
        let pool = try #require(volumes.first)
        let modelDir = poolDir.appendingPathComponent("models/org/test-model", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: modelDir.appendingPathComponent("model.safetensors"))

        try await daemon.storagePoolManager.registerModel(
            id: "org/test-model",
            storagePoolId: pool.id,
            relativePath: "models/org/test-model",
            sizeBytes: 7
        )

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let resp = try await client.execute(
                uri: "/api/delete",
                method: .delete,
                headers: headers,
                body: ByteBuffer(string: "{\"name\":\"org/test-model\"}")
            )
            #expect(resp.status == .ok)
            #expect(FileManager.default.fileExists(atPath: modelDir.path) == false)
            let dbModel = try await daemon.volumeRepository.getModel(id: "org/test-model")
            #expect(dbModel == nil)

            let missingResp = try await client.execute(
                uri: "/api/delete",
                method: .delete,
                headers: headers,
                body: ByteBuffer(string: "{\"name\":\"org/test-model\"}")
            )
            #expect(missingResp.status == .notFound)
        }

        await daemon.shutdown()
    }

    @Test func testStatsPopulatesModelStatsAndRealEngineTelemetry() async throws {
        let richTokens = [
            GenerationToken(text: "Hello", tokenIndex: 0, isFirstToken: true, ttftMs: 10.0),
            GenerationToken(
                text: "!",
                tokenIndex: 1,
                isFirstToken: false,
                isFinished: true,
                promptTokens: 42,
                completionTokens: 2,
                generationTps: 88.5,
                peakMemoryBytes: 512_000_000
            )
        ]
        let mock = MockInferenceEngine(tokensToEmit: richTokens)
        let (server, daemon, poolDir) = try await makeServer(mockEngine: mock)
        defer { try? FileManager.default.removeItem(at: poolDir) }
        let app = server.buildApplication()

        let volumes = try await daemon.storagePoolManager.listVolumes()
        let pool = try #require(volumes.first)
        try await daemon.storagePoolManager.registerModel(
            id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            storagePoolId: pool.id,
            relativePath: "qwen",
            sizeBytes: 100
        )

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            let reqBody = "{\"model\":\"mlx-community/Qwen2.5-Coder-32B-Instruct-4bit\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"stream\":false}"
            let chatResp = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: reqBody)
            )
            #expect(chatResp.status == .ok)
            let chatDTO = try JSONDecoder().decode(ChatCompletionResponse.self, from: chatResp.body)
            #expect(chatDTO.usage.promptTokens == 42)
            #expect(chatDTO.usage.completionTokens == 2)

            let statsResp = try await client.execute(uri: "/api/stats", method: .get)
            #expect(statsResp.status == .ok)
            struct ModelStat: Decodable { let model_id: String; let request_count: Int; let average_tps: Double }
            struct StatsResp: Decodable { let model_stats: [ModelStat] }
            let stats = try JSONDecoder().decode(StatsResp.self, from: statsResp.body)
            #expect(stats.model_stats.count == 1)
            #expect(stats.model_stats[0].model_id == "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit")
            #expect(stats.model_stats[0].average_tps == 88.5)

            let logs = try await daemon.requestLogRepository.fetchRecent(limit: 5)
            #expect(logs.first?.promptTokens == 42)
            #expect(logs.first?.peakMemoryBytes == 512_000_000)

            let pullResp = try await client.execute(
                uri: "/api/pull",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: "{\"name\":\"../evil-model\",\"stream\":false}")
            )
            #expect(pullResp.status == .badRequest)
        }

        await daemon.shutdown()
    }
}
