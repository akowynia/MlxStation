import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Tool Bridge API Endpoints Tests")
struct ToolBridgeEndpointsTests {

    private func makeTestServer(tokens: [GenerationToken]) async throws -> (APIServer, MLXDaemon, MockInferenceEngine) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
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
        return (server, daemon, engine)
    }

    @Test func testOpenAINonStreamingQwenXMLToolCallTranslation() async throws {
        let tokens = [
            GenerationToken(text: "<tool_call>\n<function=get_weather>\n", tokenIndex: 0, isFirstToken: true),
            GenerationToken(text: "<parameter=city>Warsaw</parameter>\n", tokenIndex: 1, isFirstToken: false),
            GenerationToken(text: "</function>\n</tool_call>", tokenIndex: 2, isFirstToken: false, isFinished: true)
        ]
        let (server, daemon, engine) = try await makeTestServer(tokens: tokens)
        let app = server.buildApplication()

        let requestJSON = """
        {
            "model": "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
            "messages": [
                {"role": "user", "content": [{"type": "text", "text": "Weather in Warsaw?"}]}
            ],
            "tools": [
                {
                    "type": "function",
                    "function": {
                        "name": "get_weather",
                        "description": "Get current weather",
                        "parameters": {
                            "$defs": {
                                "City": {"type": "string", "description": "City name"}
                            },
                            "type": "object",
                            "additionalProperties": false,
                            "properties": {
                                "city": {"$ref": "#/$defs/City"}
                            },
                            "required": ["city"]
                        }
                    }
                }
            ],
            "tool_choice": "auto",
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
            #expect(decoded.choices[0].finishReason == "tool_calls")
            #expect(decoded.choices[0].message.toolCalls?.count == 1)
            #expect(decoded.choices[0].message.toolCalls?[0].function.name == "get_weather")
            #expect(decoded.choices[0].message.toolCalls?[0].function.arguments.contains("Warsaw") == true)

            // Verify schema optimizer stripped $defs/$ref before reaching the inference engine
            let sentTools = engine.lastTools
            #expect(sentTools?.count == 1)
            let sentProps = sentTools?[0].function.parameters?.objectValue?["properties"]?.objectValue
            #expect(sentProps?["city"]?.objectValue?["$ref"] == nil)
            #expect(sentProps?["city"]?.objectValue?["type"]?.stringValue == "string")
        }

        await daemon.shutdown()
    }

    @Test func testOpenAIStreamingToolCallsSSEAndMultiTurnHistory() async throws {
        let tokens = [
            GenerationToken(text: "<tool_call>{\"name\":\"read_file\",", tokenIndex: 0, isFirstToken: true),
            GenerationToken(text: "\"arguments\":{\"path\":\"Package.swift\"", tokenIndex: 1, isFirstToken: false),
            GenerationToken(text: "}</tool_call>", tokenIndex: 2, isFirstToken: false, isFinished: true)
        ]
        let (server, daemon, _) = try await makeTestServer(tokens: tokens)
        let app = server.buildApplication()

        let requestJSON = """
        {
            "model": "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
            "messages": [
                {"role": "user", "content": "Inspect Package.swift"},
                {
                    "role": "assistant",
                    "content": null,
                    "tool_calls": [
                        {
                            "id": "call_prev_1",
                            "type": "function",
                            "function": {"name": "list_dir", "arguments": "{\\"path\\":\\".\\"}"}
                        }
                    ]
                },
                {
                    "role": "tool",
                    "tool_call_id": "call_prev_1",
                    "name": "list_dir",
                    "content": "Package.swift"
                }
            ],
            "tools": [
                {
                    "type": "function",
                    "function": {
                        "name": "read_file",
                        "parameters": {"type": "object", "properties": {"path": {"type": "string"}}}
                    }
                }
            ],
            "stream": true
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
            let rawBody = String(buffer: response.body)
            #expect(rawBody.contains("\"tool_calls\""))
            #expect(rawBody.contains("read_file"))
            #expect(rawBody.contains("Package.swift"))
            #expect(rawBody.contains("data: [DONE]"))
        }

        await daemon.shutdown()
    }

    @Test func testAnthropicStreamingToolUseWithReasoningAndRepairedJSON() async throws {
        let tokens = [
            GenerationToken(text: "<think>Checking file first.</think>", tokenIndex: 0, isFirstToken: true),
            GenerationToken(text: "Let me read it.<tool_call>{'name': 'read_file', 'arguments': {'path': 'Sources/app.swift'}</tool_call>", tokenIndex: 1, isFirstToken: false, isFinished: true)
        ]
        let (server, daemon, _) = try await makeTestServer(tokens: tokens)
        let app = server.buildApplication()

        let requestJSON = """
        {
            "model": "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
            "messages": [
                {
                    "role": "assistant",
                    "content": [
                        {"type": "tool_use", "id": "toolu_01", "name": "list_files", "input": {"dir": "."}}
                    ]
                },
                {
                    "role": "user",
                    "content": [
                        {"type": "tool_result", "tool_use_id": "toolu_01", "content": [{"type": "text", "text": "Sources/app.swift"}], "is_error": false}
                    ]
                }
            ],
            "tools": [
                {
                    "name": "read_file",
                    "description": "Read file",
                    "input_schema": {"type": "object", "properties": {"path": {"type": "string"}}}
                }
            ],
            "tool_choice": {"type": "auto"},
            "stream": true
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
            let body = String(buffer: response.body)
            #expect(body.contains("\"type\":\"thinking_delta\""))
            #expect(body.contains("Checking file first."))
            #expect(!body.contains("<think>"))
            #expect(body.contains("\"type\":\"text_delta\""))
            #expect(body.contains("Let me read it."))
            #expect(body.contains("\"type\":\"tool_use\""))
            #expect(body.contains("\"type\":\"input_json_delta\""))
            #expect(body.contains("\"stop_reason\":\"tool_use\""))

            let inputJsonLine = body
                .components(separatedBy: .newlines)
                .first { $0.hasPrefix("data: ") && $0.contains("\"input_json_delta\"") }
            #expect(inputJsonLine != nil)
            if let inputJsonLine {
                let jsonStr = String(inputJsonLine.dropFirst("data: ".count))
                let deltaEvent = try JSONDecoder().decode(AnthropicEventContentBlockDelta.self, from: Data(jsonStr.utf8))
                let partialJson = deltaEvent.delta.partialJson ?? ""
                let parsedArgs = try JSONValue.parse(from: partialJson)
                #expect(parsedArgs.objectValue?["path"]?.stringValue == "Sources/app.swift")
            }
        }

        await daemon.shutdown()
    }

    @Test func testOllamaChatNonStreamingToolCallsAndAllowlistProtection() async throws {
        let tokens = [
            GenerationToken(text: "[TOOL_CALLS][{\"name\":\"hallucinated_shell\",\"arguments\":{\"cmd\":\"rm -rf\"}},{\"name\":\"get_time\",\"arguments\":{\"tz\":\"UTC\"}}]", tokenIndex: 0, isFirstToken: true, isFinished: true)
        ]
        let (server, daemon, _) = try await makeTestServer(tokens: tokens)
        let app = server.buildApplication()

        let requestJSON = """
        {
            "model": "mlx-community/Qwen3-Coder-7B-Instruct-4bit",
            "messages": [
                {"role": "user", "content": "What time is it in UTC?"}
            ],
            "tools": [
                {
                    "type": "function",
                    "function": {
                        "name": "get_time",
                        "parameters": {"type": "object", "properties": {"tz": {"type": "string"}}}
                    }
                }
            ],
            "stream": false
        }
        """

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/api/chat",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: requestJSON)
            )

            #expect(response.status == .ok)
            let decoded = try JSONDecoder().decode(OllamaResponse.self, from: response.body)
            #expect(decoded.message?.toolCalls?.count == 1)
            #expect(decoded.message?.toolCalls?[0].function.name == "get_time")
            #expect(decoded.message?.toolCalls?[0].function.arguments.objectValue?["tz"]?.stringValue == "UTC")
        }

        await daemon.shutdown()
    }
}
