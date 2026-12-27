import Testing
import Foundation
import Darwin
@testable import MLXInference
@testable import MLXCore

@Suite("Python Engine Tests")
struct PythonEngineTests {

    @Test("IPCProtocol serialization and parsing")
    func testIPCProtocolCoding() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // 1. Ping
        let pingReq = IPCRequest.ping()
        let pingData = try encoder.encode(pingReq)
        let pingDecoded = try decoder.decode(IPCRequest.self, from: pingData)
        #expect(pingDecoded.action == "ping")

        // 2. Load
        let loadReq = IPCRequest.load(modelPath: "mlx-community/test-model")
        let loadData = try encoder.encode(loadReq)
        let loadDecoded = try decoder.decode(IPCRequest.self, from: loadData)
        #expect(loadDecoded.action == "load")
        #expect(loadDecoded.modelPath == "mlx-community/test-model")

        // 3. Generate
        let params = GenerationParameters(temperature: 0.8, topP: 0.95, maxTokens: 256)
        let genReq = IPCRequest.generate(prompt: "Write a poem", params: params)
        let genData = try encoder.encode(genReq)
        let genDecoded = try decoder.decode(IPCRequest.self, from: genData)
        #expect(genDecoded.action == "generate")
        #expect(genDecoded.prompt == "Write a poem")
        #expect(genDecoded.params?.temperature == 0.8)
        #expect(genDecoded.params?.maxTokens == 256)

        // 4. Token Response
        let tokenResp = IPCResponse(event: "token", chunk: "Hello", index: 0, isFirst: true)
        let tokenData = try encoder.encode(tokenResp)
        let tokenDecoded = try decoder.decode(IPCResponse.self, from: tokenData)
        #expect(tokenDecoded.event == "token")
        #expect(tokenDecoded.chunk == "Hello")
        #expect(tokenDecoded.index == 0)
        #expect(tokenDecoded.isFirst == true)

        // 5. Done Response
        let doneResp = IPCResponse(event: "done", promptTokens: 10, completionTokens: 42)
        let doneData = try encoder.encode(doneResp)
        let doneDecoded = try decoder.decode(IPCResponse.self, from: doneData)
        #expect(doneDecoded.event == "done")
        #expect(doneDecoded.promptTokens == 10)
        #expect(doneDecoded.completionTokens == 42)
    }

    @Test("UnixSocketClient communicates with mock server")
    func testUnixSocketCommunication() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let sockURL = tempDir.appendingPathComponent("test_mock_\(UUID().uuidString).sock")
        let sockPath = sockURL.path

        defer {
            try? FileManager.default.removeItem(at: sockURL)
        }

        // Create mock AF_UNIX server socket
        let serverFd = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(serverFd >= 0)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = sockPath.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let rawPtr = UnsafeMutableRawPointer(ptr)
            _ = pathBytes.withUnsafeBytes { buffer in
                memcpy(rawPtr, buffer.baseAddress, buffer.count)
            }
        }
        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.bind(serverFd, sockaddrPtr, addrLen)
            }
        }
        #expect(bindResult == 0)
        listen(serverFd, 1)

        // Run server in background task
        let serverTask = Task.detached {
            let clientFd = accept(serverFd, nil, nil)
            guard clientFd >= 0 else { return }

            // Read request
            var buf = [UInt8](repeating: 0, count: 1024)
            let readBytes = read(clientFd, &buf, buf.count)
            if readBytes > 0 {
                // Respond with pong
                let response = "{\"event\":\"pong\"}\n"
                _ = response.withCString { ptr in
                    write(clientFd, ptr, strlen(ptr))
                }
            }
            close(clientFd)
            close(serverFd)
        }

        // Test client connect & send
        let client = UnixSocketClient()
        try await client.connect(toSocketPath: sockPath)
        #expect(await client.isConnected == true)

        try await client.sendRequest(.ping())
        let resp = try await client.readResponse()
        #expect(resp?.event == "pong")

        await client.disconnect()
        #expect(await client.isConnected == false)

        _ = await serverTask.value
    }

    @Test("SubprocessManager probing and candidate discovery")
    func testSubprocessManagerProbing() throws {
        SubprocessManager.clearPythonCache()

        let candidates = SubprocessManager.candidatePythonPaths()
        #expect(!candidates.isEmpty)

        // Verify deduplication
        let candidateSet = Set(candidates)
        #expect(candidateSet.count == candidates.count)

        // Inspect environment (should not crash regardless of machine state)
        let info = SubprocessManager.inspectPythonEnvironment()
        if let info = info {
            #expect(FileManager.default.isExecutableFile(atPath: info.executableURL.path))
            if info.hasMLX {
                #expect(info.mlxVersion != nil)
            }
        }
    }

    @Test("Custom python without MLX throws descriptive error")
    func testCustomPythonWithoutMLX() throws {
        let systemPython = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: systemPython.path) else { return }

        let info = SubprocessManager.probePython(executableURL: systemPython)
        if let info = info, !info.hasMLX {
            #expect(throws: MLXStationError.self) {
                try SubprocessManager.resolvePythonExecutable(customURL: systemPython)
            }
        }
    }

    @Test("AdaptiveInferenceEngine initial state and creation")
    func testAdaptiveInferenceEngine() async throws {
        let engine = InferenceEngineFactory.createAdaptiveEngine()
        #expect(engine.engineType == .nativeSwift)
        let status = await engine.status
        #expect(status == .idle)
    }
}
