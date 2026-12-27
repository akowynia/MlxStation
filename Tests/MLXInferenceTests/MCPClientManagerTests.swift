import Testing
import Foundation
import MLXInference

@Suite("MCP Client & Tool Repair Trace Tests")
struct MCPClientManagerTests {

    @Test func testJSONRepairEngineAppliedRules() {
        let engine = JSONRepairEngine()

        let clean = engine.repairAndParseObject(from: "{\"city\":\"Warsaw\"}")
        #expect(clean != nil)
        #expect(clean?.wasRepaired == false)
        #expect(clean?.appliedRules.isEmpty == true)

        let broken = "Here is JSON:\n```json\n{'city': 'Warsaw', 'ok': True, 'extra': None,}\n```"
        let repaired = engine.repairAndParseObject(from: broken)
        #expect(repaired != nil)
        #expect(repaired?.wasRepaired == true)
        #expect(repaired?.appliedRules.contains("strip_markdown_fences") == true)
        #expect(repaired?.appliedRules.contains("single_to_double_quotes") == true)
        #expect(repaired?.appliedRules.contains("python_literals") == true)
        #expect(repaired?.appliedRules.contains("remove_trailing_comma") == true)
    }

    @Test func testToolCallStreamParserTraceSnapshot() {
        let tool = CanonicalToolDefinition(
            function: CanonicalToolFunction(
                name: "lookup",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object(["q": .object(["type": .string("string")])])
                ])
            )
        )
        let parser = ToolCallStreamParser(allowedTools: [tool], toolChoice: .auto, isolateReasoning: true)
        _ = parser.processChunk("<think>Let me look it up.</think>")
        _ = parser.processChunk("<tool_call>{'name':'lookup','arguments':{'q':'swift',}}</tool_call>")
        _ = parser.finish()

        let snapshot = parser.traceSnapshot()
        #expect(snapshot.reasoningText == "Let me look it up.")
        #expect(snapshot.detectedTagKinds.contains("hermes_or_qwen_xml"))
        #expect(snapshot.repairs.count == 1)
        #expect(snapshot.repairs[0].wasRepaired == true)
        #expect(snapshot.repairs[0].appliedRules.contains("single_to_double_quotes"))
        #expect(snapshot.repairs[0].appliedRules.contains("remove_trailing_comma"))
    }

    @Test func testMCPValidationRejectsUnsafeConfigs() {
        #expect(throws: MCPClientError.self) {
            try MCPClientManager.validateConfig(
                MCPServerConfig(name: "EmptyCmd", transport: .stdio, command: "")
            )
        }
        #expect(throws: MCPClientError.self) {
            try MCPClientManager.validateConfig(
                MCPServerConfig(name: "NullByte", transport: .stdio, command: "python3\0evil")
            )
        }
        #expect(throws: MCPClientError.self) {
            try MCPClientManager.validateConfig(
                MCPServerConfig(name: "FileURL", transport: .httpSSE, endpointURL: "file:///etc/passwd")
            )
        }
        #expect(throws: MCPClientError.self) {
            try MCPClientManager.validateConfig(
                MCPServerConfig(name: "FTP", transport: .httpSSE, endpointURL: "ftp://example.com/mcp")
            )
        }
    }

    @Test func testMCPStdioLifecycleToolsListAndCall() async throws {
        let mockServerScript = """
        import json, sys
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if method == "initialize":
                resp = {"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": "2024-11-05", "capabilities": {}}}
            elif method == "tools/list":
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "tools": [{
                            "name": "echo",
                            "description": "Echo input text",
                            "inputSchema": {
                                "type": "object",
                                "properties": {"text": {"type": "string"}},
                                "required": ["text"]
                            }
                        }]
                    }
                }
            elif method == "tools/call":
                args = (msg.get("params") or {}).get("arguments") or {}
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": "echo:" + str(args.get("text", ""))}],
                        "isError": False
                    }
                }
            else:
                continue
            sys.stdout.write(json.dumps(resp) + "\\n")
            sys.stdout.flush()
        """

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlxstation_mcp_mock_\(UUID().uuidString).py")
        try mockServerScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let manager = MCPClientManager(timeoutSeconds: 10.0)
        let config = MCPServerConfig(
            name: "Local Echo",
            transport: .stdio,
            command: "python3",
            arguments: ["-u", scriptURL.path]
        )
        try await manager.addOrUpdateServer(config)

        let tools = try await manager.connect(serverId: config.id)
        #expect(tools.count == 1)
        #expect(tools[0].originalName == "echo")
        #expect(tools[0].namespacedName == "mcp__local_echo__echo")

        let canonical = await manager.canonicalToolDefinitions()
        #expect(canonical.count == 1)
        #expect(canonical[0].function.name == "mcp__local_echo__echo")

        let result = try await manager.callTool(
            namespacedName: "mcp__local_echo__echo",
            arguments: .object(["text": .string("hello")])
        )
        #expect(result.isError == false)
        #expect(result.contentText == "echo:hello")

        await manager.disconnect(serverId: config.id)
        let remaining = await manager.availableTools()
        #expect(remaining.isEmpty)
    }
}
