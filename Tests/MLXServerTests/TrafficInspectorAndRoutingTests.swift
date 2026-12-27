import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Traffic Inspector & Smart Routing Tests")
struct TrafficInspectorAndRoutingTests {

    @Test func testRingBufferEvictionAndPayloadTruncation() async {
        let store = TrafficInspectorStore(capacity: 200, maxPayloadLength: 128)
        let longPrompt = String(repeating: "A", count: 500)

        for idx in 0..<250 {
            let record = TrafficTraceRecord(
                method: "POST",
                endpoint: "/v1/chat/completions",
                model: "model-\(idx)",
                statusCode: idx == 249 ? 500 : 200,
                timings: TrafficTimings(queueMs: 1.0, prefillMs: 2.0, decodeMs: 3.0, ttftMs: 3.0, totalMs: 6.0),
                toolBridge: ToolBridgeTrace(
                    detectedDialect: "hermesJSON",
                    supportsNativeTemplate: true,
                    usedPromptBridge: false,
                    compiledPrompt: longPrompt,
                    reasoningBlock: nil
                )
            )
            await store.record(record, privacyMode: false)
        }

        let storedCount = await store.count
        #expect(storedCount == 200)

        let recent = await store.recentTraces(limit: 200)
        #expect(recent.count == 200)
        #expect(recent.first?.model == "model-249")
        #expect(recent.last?.model == "model-50")
        #expect(recent.first?.toolBridge?.compiledPrompt?.hasSuffix("...[truncated]") == true)

        let errorsOnly = await store.recentTraces(errorsOnly: true)
        #expect(errorsOnly.count == 1)
        #expect(errorsOnly.first?.model == "model-249")
    }

    @Test func testSecretRedactionAndPrivacyMode() async {
        let store = TrafficInspectorStore(capacity: 50)
        let secretPrompt = "Authorization: Bearer supersecret123456 token sk-abc1234567890 hf_xyz987654321 password=myTopSecret!"
        let secretRaw = "{'api_key': 'mlxs_adm_1234567890',}"
        let secretRepaired = "{\"api_key\":\"mlxs_adm_1234567890\"}"

        let trace = TrafficTraceRecord(
            method: "POST",
            endpoint: "/v1/chat/completions",
            model: "test-model",
            statusCode: 500,
            timings: TrafficTimings(queueMs: 2.5, prefillMs: 10.0, decodeMs: 20.0, ttftMs: 12.5, totalMs: 32.5),
            toolBridge: ToolBridgeTrace(
                detectedDialect: "qwen3XML",
                supportsNativeTemplate: true,
                usedPromptBridge: false,
                compiledPrompt: secretPrompt,
                reasoningBlock: "Using key sk-reasoning123456789",
                repairs: [
                    ToolBridgeRepairTrace(
                        toolName: "call_api",
                        rawPayload: secretRaw,
                        repairedJSON: secretRepaired,
                        wasRepaired: true,
                        appliedRules: ["single_to_double_quotes", "remove_trailing_comma"]
                    )
                ]
            ),
            errorMessage: "Failed with Bearer leaked999999999"
        )

        // Normal mode -> secrets redacted, structure preserved
        await store.record(trace, privacyMode: false)
        let normal = await store.recentTraces(limit: 1).first
        #expect(normal != nil)
        #expect(normal?.privacyRedacted == false)
        #expect(normal?.toolBridge?.compiledPrompt?.contains("supersecret123456") == false)
        #expect(normal?.toolBridge?.compiledPrompt?.contains("sk-abc1234567890") == false)
        #expect(normal?.toolBridge?.compiledPrompt?.contains("hf_xyz987654321") == false)
        #expect(normal?.toolBridge?.compiledPrompt?.contains("myTopSecret") == false)
        #expect(normal?.toolBridge?.reasoningBlock?.contains("sk-reasoning123456789") == false)
        #expect(normal?.toolBridge?.repairs.first?.rawPayload.contains("mlxs_adm_1234567890") == false)
        #expect(normal?.toolBridge?.repairs.first?.repairedJSON.contains("mlxs_adm_1234567890") == false)
        #expect(normal?.errorMessage?.contains("leaked999999999") == false)

        // Privacy mode -> content payloads stripped, timings & repair metadata preserved
        await store.record(trace, privacyMode: true)
        let privateTrace = await store.recentTraces(limit: 1).first
        #expect(privateTrace != nil)
        #expect(privateTrace?.privacyRedacted == true)
        #expect(privateTrace?.toolBridge?.compiledPrompt == nil)
        #expect(privateTrace?.toolBridge?.reasoningBlock == nil)
        #expect(privateTrace?.toolBridge?.detectedDialect == "qwen3XML")
        #expect(privateTrace?.toolBridge?.hadJSONRepair == true)
        #expect(privateTrace?.toolBridge?.repairs.first?.rawPayload == "")
        #expect(privateTrace?.toolBridge?.repairs.first?.repairedJSON == "")
        #expect(privateTrace?.toolBridge?.repairs.first?.toolName == "[REDACTED]")
        #expect(privateTrace?.toolBridge?.repairs.first?.appliedRules == ["single_to_double_quotes", "remove_trailing_comma"])
        #expect(privateTrace?.timings.totalMs == 32.5)
    }

    @Test func testModelRouterFallbackAndValidation() async throws {
        let monitor = MemoryPressureMonitor()
        let router = ModelRouter(memoryPressureMonitor: monitor)

        try await router.upsertRoute(
            ModelAliasRoute(
                alias: "coder",
                primaryModelId: "mlx-community/Qwen3-Coder-30B-4bit",
                fallbackModelId: "mlx-community/Qwen3-Coder-7B-4bit",
                profileOverride: RoutingProfileOverride(temperature: 0.2, maxTokens: 4096),
                fallbackOnMemoryWarning: true
            )
        )
        try await router.upsertRoute(
            ModelAliasRoute(
                alias: "fast",
                primaryModelId: "mlx-community/Llama-3.2-3B-Instruct-4bit",
                fallbackModelId: nil,
                fallbackOnMemoryWarning: true
            )
        )

        // Normal memory pressure -> primary
        let normalRes = await router.resolve(modelName: "coder:latest")
        #expect(normalRes.matchedAlias == "coder")
        #expect(normalRes.targetModelId == "mlx-community/Qwen3-Coder-30B-4bit")
        #expect(normalRes.usedFallback == false)
        #expect(normalRes.profileOverride?.temperature == 0.2)

        // Warning memory pressure -> fallback
        await monitor.simulatePressure(level: .warning)
        let warningRes = await router.resolve(modelName: "coder")
        #expect(warningRes.targetModelId == "mlx-community/Qwen3-Coder-7B-4bit")
        #expect(warningRes.usedFallback == true)
        #expect(warningRes.fallbackReason == "memory_pressure_warning")

        // No fallback defined -> stays on primary
        let fastWarningRes = await router.resolve(modelName: "fast")
        #expect(fastWarningRes.targetModelId == "mlx-community/Llama-3.2-3B-Instruct-4bit")
        #expect(fastWarningRes.usedFallback == false)

        // Critical memory pressure -> fallback
        await monitor.simulatePressure(level: .critical)
        let critRes = await router.resolve(modelName: "coder")
        #expect(critRes.targetModelId == "mlx-community/Qwen3-Coder-7B-4bit")
        #expect(critRes.usedFallback == true)
        #expect(critRes.fallbackReason == "memory_pressure_critical")

        // Validation rejects self-loop and traversal
        await #expect(throws: ModelRouterError.self) {
            try await router.upsertRoute(
                ModelAliasRoute(alias: "../evil", primaryModelId: "some-model")
            )
        }
        await #expect(throws: ModelRouterError.self) {
            try await router.upsertRoute(
                ModelAliasRoute(alias: "loop", primaryModelId: "loop")
            )
        }
    }

    @Test func testInspectorAndRoutingAdminRBAC() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let security = SecurityConfiguration(
            requireAuthOnLocalhost: true,
            exposeToNetwork: false,
            tokenValidator: { token in
                if SecretStore.timingSafeEquals(token, "admin-key") { return .admin }
                if SecretStore.timingSafeEquals(token, "inf-key") { return .inference }
                return .none
            }
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            securityConfiguration: security,
            daemon: daemon,
            engine: MockInferenceEngine()
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            // Unauthenticated -> 401
            let unauthInspector = try await client.execute(uri: "/api/inspector/traces", method: .get)
            #expect(unauthInspector.status == .unauthorized)
            let unauthRouting = try await client.execute(uri: "/api/routing/aliases", method: .get)
            #expect(unauthRouting.status == .unauthorized)

            // Inference key -> 403
            var infHeaders = HTTPFields()
            infHeaders[.authorization] = "Bearer inf-key"
            let infInspector = try await client.execute(uri: "/api/inspector/traces", method: .get, headers: infHeaders)
            #expect(infInspector.status == .forbidden)
            let infRouting = try await client.execute(uri: "/api/routing/aliases", method: .get, headers: infHeaders)
            #expect(infRouting.status == .forbidden)

            // Admin key -> 200
            var adminHeaders = HTTPFields()
            adminHeaders[.authorization] = "Bearer admin-key"
            let adminInspector = try await client.execute(uri: "/api/inspector/traces", method: .get, headers: adminHeaders)
            #expect(adminInspector.status == .ok)
            let adminRouting = try await client.execute(uri: "/api/routing/aliases", method: .get, headers: adminHeaders)
            #expect(adminRouting.status == .ok)
        }

        await daemon.shutdown()
    }

    @Test func testChatCompletionWithToolsProducesInspectorTraceWithDialectAndJSONRepair() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let tokens = [
            GenerationToken(text: "<think>Need weather data</think>", tokenIndex: 0, isFirstToken: true, promptTokens: 24, promptEvalTps: 240.0),
            GenerationToken(text: "<tool_call>{'name': 'get_weather', 'arguments': {'city': 'Warsaw',}}</tool_call>", tokenIndex: 1, isFirstToken: false, isFinished: true, promptTokens: 24, completionTokens: 18, generationTps: 60.0)
        ]
        let engine = MockInferenceEngine(tokensToEmit: tokens)

        let pool = try await daemon.storagePoolManager.registerPool(
            path: FileManager.default.temporaryDirectory,
            alias: "TestPool",
            isDefault: true
        )
        try await daemon.volumeRepository.insertModel(
            RegisteredModelRecord(
                id: "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
                storagePoolId: pool.id,
                relativePath: "qwen3",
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
        let app = server.buildApplication()

        let requestJSON = """
        {
            "model": "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
            "messages": [
                {"role": "user", "content": "Weather in Warsaw?"}
            ],
            "tools": [
                {
                    "type": "function",
                    "function": {
                        "name": "get_weather",
                        "description": "Get weather",
                        "parameters": {
                            "type": "object",
                            "properties": {"city": {"type": "string"}}
                        }
                    }
                }
            ],
            "stream": false
        }
        """

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let chatResponse = try await client.execute(
                uri: "/v1/chat/completions",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestJSON)
            )
            #expect(chatResponse.status == .ok)

            let tracesResponse = try await client.execute(
                uri: "/api/inspector/traces?repaired_only=true",
                method: .get
            )
            #expect(tracesResponse.status == .ok)

            struct TracesPayload: Decodable {
                let traces: [TrafficTraceRecord]
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(TracesPayload.self, from: tracesResponse.body)
            #expect(decoded.traces.count == 1)

            let trace = decoded.traces[0]
            #expect(trace.endpoint == "/v1/chat/completions")
            #expect(trace.statusCode == 200)
            #expect(trace.timings.promptTokens == 24)
            #expect(trace.timings.completionTokens == 18)
            #expect(trace.timings.prefillMs > 0)

            let bridge = try #require(trace.toolBridge)
            #expect(bridge.detectedDialect == "qwen3XML")
            #expect(bridge.hadJSONRepair == true)
            #expect(bridge.reasoningBlock?.contains("Need weather data") == true)
            #expect(bridge.compiledPrompt?.isEmpty == false)

            let repair = try #require(bridge.repairs.first)
            #expect(repair.wasRepaired == true)
            #expect(repair.toolName == "get_weather")
            #expect(repair.appliedRules.contains("single_to_double_quotes"))
            #expect(repair.appliedRules.contains("remove_trailing_comma"))
            #expect(repair.rawPayload.contains("'city': 'Warsaw',"))
            #expect(repair.repairedJSON.contains("\"Warsaw\""))
        }

        await daemon.shutdown()
    }
}
