import Foundation
import Darwin
import MLXCore

public enum MCPTransportType: String, Codable, Sendable, CaseIterable {
    case stdio
    case httpSSE
}

public struct MCPServerConfig: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var transport: MCPTransportType
    public var command: String?
    public var arguments: [String]
    public var environment: [String: String]
    public var endpointURL: String?
    public var headers: [String: String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        transport: MCPTransportType,
        command: String? = nil,
        arguments: [String] = [],
        environment: [String: String] = [:],
        endpointURL: String? = nil,
        headers: [String: String] = [:],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.transport = transport
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.endpointURL = endpointURL
        self.headers = headers
        self.isEnabled = isEnabled
    }
}

public struct MCPToolDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let serverId: UUID
    public let serverName: String
    public let originalName: String
    public let namespacedName: String
    public let description: String?
    public let inputSchema: JSONValue?

    public init(
        serverId: UUID,
        serverName: String,
        originalName: String,
        namespacedName: String,
        description: String? = nil,
        inputSchema: JSONValue? = nil
    ) {
        self.id = namespacedName
        self.serverId = serverId
        self.serverName = serverName
        self.originalName = originalName
        self.namespacedName = namespacedName
        self.description = description
        self.inputSchema = inputSchema
    }
}

public struct MCPToolCallResult: Codable, Sendable, Equatable {
    public let contentText: String
    public let isError: Bool
    public let durationMs: Double

    public init(contentText: String, isError: Bool, durationMs: Double) {
        self.contentText = contentText
        self.isError = isError
        self.durationMs = durationMs
    }
}

public enum MCPServerStatus: Codable, Sendable, Equatable {
    case disconnected
    case connecting
    case connected(toolCount: Int)
    case error(String)
}

public enum MCPClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidConfiguration(String)
    case executableNotFound(String)
    case serverNotFound(UUID)
    case notConnected(String)
    case toolNotFound(String)
    case protocolError(String)
    case timeout(String)
    case responseTooLarge(Int)
    case transportError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg): return "Invalid MCP configuration: \(msg)"
        case .executableNotFound(let cmd): return "MCP executable not found: \(cmd)"
        case .serverNotFound(let id): return "MCP server not found: \(id.uuidString)"
        case .notConnected(let name): return "MCP server '\(name)' is not connected."
        case .toolNotFound(let name): return "MCP tool not found: \(name)"
        case .protocolError(let msg): return "MCP protocol error: \(msg)"
        case .timeout(let msg): return "MCP operation timed out: \(msg)"
        case .responseTooLarge(let limit): return "MCP response exceeded \(limit) byte limit."
        case .transportError(let msg): return "MCP transport error: \(msg)"
        }
    }
}

/// Manages Model Context Protocol (MCP) server connections over stdio and HTTP/SSE,
/// exposing discovered tools in canonical format with safe namespacing and strict validation.
public actor MCPClientManager {
    public static let maxResponseBytes = 2 * 1024 * 1024 // 2 MB cap
    public static let defaultTimeoutSeconds: TimeInterval = 30.0
    public static let protocolVersion = "2024-11-05"

    private final class StdioSession: @unchecked Sendable {
        let process: Process
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle
        let stderrHandle: FileHandle
        private let lineLock = NSLock()
        private var readBuffer = Data()
        private var stderrTail = ""
        private var nextRequestId: Int = 1

        init(process: Process, stdinHandle: FileHandle, stdoutHandle: FileHandle, stderrHandle: FileHandle) {
            self.process = process
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            self.stderrHandle = stderrHandle

            stderrHandle.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty, let self else { return }
                let text = String(decoding: chunk, as: UTF8.self)
                self.lineLock.lock()
                self.stderrTail.append(text)
                if self.stderrTail.count > 4096 {
                    self.stderrTail = String(self.stderrTail.suffix(4096))
                }
                self.lineLock.unlock()
            }
        }

        func allocateId() -> Int {
            lineLock.lock()
            let id = nextRequestId
            nextRequestId += 1
            lineLock.unlock()
            return id
        }

        func currentStderrRedacted() -> String {
            lineLock.lock()
            let copy = stderrTail
            lineLock.unlock()
            return SecretRedactor.redact(copy.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: 1024)
        }

        func writeJSONLine(_ object: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: object, options: [])
            data.append(0x0A)
            try stdinHandle.write(contentsOf: data)
        }

        func readLineData(maxBytes: Int) throws -> Data? {
            while true {
                lineLock.lock()
                if let nlIndex = readBuffer.firstIndex(of: 0x0A) {
                    let line = readBuffer.subdata(in: readBuffer.startIndex..<nlIndex)
                    readBuffer.removeSubrange(readBuffer.startIndex...nlIndex)
                    lineLock.unlock()
                    return line
                }
                if readBuffer.count > maxBytes {
                    lineLock.unlock()
                    throw MCPClientError.responseTooLarge(maxBytes)
                }
                lineLock.unlock()

                let chunk = stdoutHandle.availableData
                if chunk.isEmpty {
                    return nil
                }
                lineLock.lock()
                readBuffer.append(chunk)
                lineLock.unlock()
            }
        }

        func terminate() {
            stderrHandle.readabilityHandler = nil
            try? stdinHandle.close()
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            try? stdoutHandle.close()
            try? stderrHandle.close()
        }
    }

    private struct HTTPSessionState {
        var sessionId: String?
        var messageEndpointURL: URL
        var nextRequestId: Int = 1
    }

    private let persistenceURL: URL?
    private let timeoutSeconds: TimeInterval
    private var configs: [UUID: MCPServerConfig] = [:]
    private var statuses: [UUID: MCPServerStatus] = [:]
    private var stdioSessions: [UUID: StdioSession] = [:]
    private var httpSessions: [UUID: HTTPSessionState] = [:]
    private var discoveredTools: [UUID: [MCPToolDescriptor]] = [:]

    public init(
        persistenceURL: URL? = nil,
        timeoutSeconds: TimeInterval = MCPClientManager.defaultTimeoutSeconds
    ) {
        self.persistenceURL = persistenceURL
        self.timeoutSeconds = max(1.0, timeoutSeconds)
    }

    public func loadConfigs() -> [MCPServerConfig] {
        guard let persistenceURL, FileManager.default.fileExists(atPath: persistenceURL.path) else {
            return configs.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
        }
        if let data = try? Data(contentsOf: persistenceURL),
           let decoded = try? JSONDecoder().decode([MCPServerConfig].self, from: data) {
            var map: [UUID: MCPServerConfig] = [:]
            for cfg in decoded {
                map[cfg.id] = cfg
                if statuses[cfg.id] == nil {
                    statuses[cfg.id] = .disconnected
                }
            }
            configs = map
        }
        return configs.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public func allServers() -> [MCPServerConfig] {
        configs.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public func serverStatuses() -> [UUID: MCPServerStatus] {
        statuses
    }

    public func availableTools() -> [MCPToolDescriptor] {
        discoveredTools.values.flatMap { $0 }.sorted { $0.namespacedName < $1.namespacedName }
    }

    public func canonicalToolDefinitions() -> [CanonicalToolDefinition] {
        availableTools().map { tool in
            CanonicalToolDefinition(
                type: "function",
                function: CanonicalToolFunction(
                    name: tool.namespacedName,
                    description: tool.description,
                    parameters: tool.inputSchema ?? .object([
                        "type": .string("object"),
                        "properties": .object([:])
                    ])
                )
            )
        }
    }

    public func addOrUpdateServer(_ config: MCPServerConfig) throws {
        try Self.validateConfig(config)
        configs[config.id] = config
        if statuses[config.id] == nil {
            statuses[config.id] = .disconnected
        }
        try persistConfigs()
    }

    public func removeServer(id: UUID) async {
        await disconnect(serverId: id)
        configs.removeValue(forKey: id)
        statuses.removeValue(forKey: id)
        try? persistConfigs()
    }

    public static func validateConfig(_ config: MCPServerConfig) throws {
        let trimmedName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw MCPClientError.invalidConfiguration("Server name cannot be empty.")
        }
        guard !trimmedName.contains("\0") else {
            throw MCPClientError.invalidConfiguration("Server name contains null byte.")
        }

        switch config.transport {
        case .stdio:
            let cmd = config.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !cmd.isEmpty else {
                throw MCPClientError.invalidConfiguration("stdio command cannot be empty.")
            }
            if cmd.contains("\0") {
                throw MCPClientError.invalidConfiguration("stdio command contains null byte.")
            }
            if config.arguments.contains(where: { $0.contains("\0") }) {
                throw MCPClientError.invalidConfiguration("stdio arguments contain null byte.")
            }
        case .httpSSE:
            let rawURL = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawURL.isEmpty,
                  let url = URL(string: rawURL),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  url.host != nil else {
                throw MCPClientError.invalidConfiguration("HTTP/SSE endpoint URL must use http:// or https:// with a valid host.")
            }
        }
    }

    public func connect(serverId: UUID) async throws -> [MCPToolDescriptor] {
        guard let config = configs[serverId] else {
            throw MCPClientError.serverNotFound(serverId)
        }
        try Self.validateConfig(config)
        await disconnect(serverId: serverId)
        statuses[serverId] = .connecting

        do {
            switch config.transport {
            case .stdio:
                let session = try startStdioProcess(config: config)
                stdioSessions[serverId] = session
            case .httpSSE:
                guard let rawURL = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let url = URL(string: rawURL) else {
                    throw MCPClientError.invalidConfiguration("Missing HTTP/SSE endpoint URL.")
                }
                httpSessions[serverId] = HTTPSessionState(sessionId: nil, messageEndpointURL: url)
            }

            _ = try await sendRequest(
                serverId: serverId,
                method: "initialize",
                params: [
                    "protocolVersion": Self.protocolVersion,
                    "capabilities": [:] as [String: Any],
                    "clientInfo": [
                        "name": "MLXStation",
                        "version": "1.0.0"
                    ]
                ]
            )
            try? await sendNotification(serverId: serverId, method: "notifications/initialized", params: nil)

            let toolsResponse = try await sendRequest(serverId: serverId, method: "tools/list", params: nil)
            let descriptors = parseToolList(response: toolsResponse, config: config)
            discoveredTools[serverId] = descriptors
            statuses[serverId] = .connected(toolCount: descriptors.count)
            return descriptors
        } catch {
            await disconnect(serverId: serverId)
            let safeError = SecretRedactor.redact(error.localizedDescription, maxLength: 512)
            statuses[serverId] = .error(safeError)
            throw error
        }
    }

    public func disconnect(serverId: UUID) async {
        if let session = stdioSessions.removeValue(forKey: serverId) {
            session.terminate()
        }
        httpSessions.removeValue(forKey: serverId)
        discoveredTools.removeValue(forKey: serverId)
        if configs[serverId] != nil {
            statuses[serverId] = .disconnected
        }
    }

    public func disconnectAll() async {
        let ids = Array(Set(stdioSessions.keys).union(httpSessions.keys))
        for id in ids {
            await disconnect(serverId: id)
        }
    }

    public func callTool(namespacedName: String, arguments: JSONValue) async throws -> MCPToolCallResult {
        guard let descriptor = availableTools().first(where: { $0.namespacedName == namespacedName }) else {
            throw MCPClientError.toolNotFound(namespacedName)
        }
        let start = Date()
        let argDict: [String: Any]
        if let sendableDict = arguments.toSendableDictionary() {
            argDict = sendableDict
        } else {
            argDict = [:]
        }

        let result = try await sendRequest(
            serverId: descriptor.serverId,
            method: "tools/call",
            params: [
                "name": descriptor.originalName,
                "arguments": argDict
            ]
        )

        let durationMs = max(0.0, Date().timeIntervalSince(start) * 1000.0)
        let isError = (result["isError"] as? Bool) ?? false
        let contentText = extractContentText(from: result)
        return MCPToolCallResult(
            contentText: SecretRedactor.redact(contentText, maxLength: 16_384),
            isError: isError,
            durationMs: durationMs
        )
    }

    // MARK: - Transport Dispatch

    private func sendRequest(
        serverId: UUID,
        method: String,
        params: [String: Any]?
    ) async throws -> [String: Any] {
        guard let config = configs[serverId] else {
            throw MCPClientError.serverNotFound(serverId)
        }

        switch config.transport {
        case .stdio:
            guard let session = stdioSessions[serverId] else {
                throw MCPClientError.notConnected(config.name)
            }
            let reqId = session.allocateId()
            var payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": reqId,
                "method": method
            ]
            if let params { payload["params"] = params }
            try session.writeJSONLine(payload)
            return try await waitForStdioResponse(session: session, expectedId: reqId, method: method)

        case .httpSSE:
            guard var state = httpSessions[serverId] else {
                throw MCPClientError.notConnected(config.name)
            }
            let reqId = state.nextRequestId
            state.nextRequestId += 1
            httpSessions[serverId] = state

            var payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": reqId,
                "method": method
            ]
            if let params { payload["params"] = params }
            return try await sendHTTPJSONRPC(
                serverId: serverId,
                config: config,
                payload: payload,
                expectedId: reqId,
                method: method
            )
        }
    }

    private func sendNotification(
        serverId: UUID,
        method: String,
        params: [String: Any]?
    ) async throws {
        guard let config = configs[serverId] else { return }
        var payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method
        ]
        if let params { payload["params"] = params }

        switch config.transport {
        case .stdio:
            if let session = stdioSessions[serverId] {
                try session.writeJSONLine(payload)
            }
        case .httpSSE:
            guard let state = httpSessions[serverId] else { return }
            var request = URLRequest(url: state.messageEndpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = timeoutSeconds
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let sessionId = state.sessionId {
                request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id")
            }
            for (k, v) in config.headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    private func startStdioProcess(config: MCPServerConfig) throws -> StdioSession {
        guard let rawCommand = config.command?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCommand.isEmpty else {
            throw MCPClientError.invalidConfiguration("stdio command is empty.")
        }

        let executableURL = try Self.resolveExecutableURL(rawCommand)
        let process = Process()
        process.executableURL = executableURL
        process.arguments = config.arguments

        // Build clean environment preserving essential lookup variables without passing unrelated secrets
        var env: [String: String] = [:]
        let processEnv = ProcessInfo.processInfo.environment
        for key in ["PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "USER", "SHELL"] {
            if let val = processEnv[key] {
                env[key] = val
            }
        }
        for (k, v) in config.environment {
            if !k.contains("\0") && !v.contains("\0") {
                env[k] = v
            }
        }
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw MCPClientError.transportError(SecretRedactor.redact(error.localizedDescription, maxLength: 512))
        }

        return StdioSession(
            process: process,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            stderrHandle: stderrPipe.fileHandleForReading
        )
    }

    private func waitForStdioResponse(
        session: StdioSession,
        expectedId: Int,
        method: String
    ) async throws -> [String: Any] {
        let timeoutNs = UInt64(timeoutSeconds * 1_000_000_000)
        let rawResultData = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                while true {
                    guard let lineData = try session.readLineData(maxBytes: Self.maxResponseBytes) else {
                        let stderrText = session.currentStderrRedacted()
                        let suffix = stderrText.isEmpty ? "" : " (\(stderrText))"
                        throw MCPClientError.transportError("MCP stdio stream closed unexpectedly during \(method)\(suffix)")
                    }
                    if lineData.isEmpty { continue }
                    guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                        continue
                    }
                    let respId = Self.extractNumericId(obj["id"])
                    if respId == expectedId {
                        return lineData
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw MCPClientError.timeout("MCP request '\(method)' exceeded \(Int(self.timeoutSeconds))s.")
            }

            guard let first = try await group.next() else {
                throw MCPClientError.protocolError("No response received for \(method).")
            }
            group.cancelAll()
            return first
        }

        guard let obj = try? JSONSerialization.jsonObject(with: rawResultData) as? [String: Any] else {
            throw MCPClientError.protocolError("Unable to parse JSON-RPC response for \(method).")
        }
        if let errorObj = obj["error"] as? [String: Any] {
            let message = (errorObj["message"] as? String) ?? "Unknown JSON-RPC error"
            throw MCPClientError.protocolError(SecretRedactor.redact(message, maxLength: 512))
        }
        if let result = obj["result"] as? [String: Any] {
            return result
        }
        return [:]
    }

    private func sendHTTPJSONRPC(
        serverId: UUID,
        config: MCPServerConfig,
        payload: [String: Any],
        expectedId: Int,
        method: String
    ) async throws -> [String: Any] {
        guard let state = httpSessions[serverId] else {
            throw MCPClientError.notConnected(config.name)
        }

        var request = URLRequest(url: state.messageEndpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionId = state.sessionId {
            request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id")
        }
        for (k, v) in config.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard data.count <= Self.maxResponseBytes else {
            throw MCPClientError.responseTooLarge(Self.maxResponseBytes)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MCPClientError.transportError("Non-HTTP response from MCP server.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let bodyPreview = SecretRedactor.redact(String(decoding: data.prefix(512), as: UTF8.self), maxLength: 512)
            throw MCPClientError.transportError("HTTP \(httpResponse.statusCode) during \(method): \(bodyPreview)")
        }

        if let newSessionId = httpResponse.value(forHTTPHeaderField: "Mcp-Session-Id"), !newSessionId.isEmpty {
            httpSessions[serverId]?.sessionId = newSessionId
        }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let jsonObject: [String: Any]?
        if contentType.contains("text/event-stream") {
            jsonObject = Self.parseSSEResponse(data: data, expectedId: expectedId)
        } else {
            jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        guard let obj = jsonObject else {
            throw MCPClientError.protocolError("Unable to parse JSON-RPC response for \(method).")
        }
        if let errorObj = obj["error"] as? [String: Any] {
            let message = (errorObj["message"] as? String) ?? "Unknown JSON-RPC error"
            throw MCPClientError.protocolError(SecretRedactor.redact(message, maxLength: 512))
        }
        return (obj["result"] as? [String: Any]) ?? [:]
    }

    // MARK: - Helpers

    public static func resolveExecutableURL(_ rawCommand: String) throws -> URL {
        let fm = FileManager.default
        if rawCommand.hasPrefix("/") {
            let url = URL(fileURLWithPath: rawCommand)
            guard fm.isExecutableFile(atPath: url.path) else {
                throw MCPClientError.executableNotFound(rawCommand)
            }
            return url
        }

        if rawCommand.contains("/") || rawCommand.contains("..") {
            throw MCPClientError.invalidConfiguration("Relative executable paths are not allowed; use an absolute path or binary name in PATH.")
        }

        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"
        var searchDirs = envPath.split(separator: ":").map(String.init)
        for standardDir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] {
            if !searchDirs.contains(standardDir) {
                searchDirs.append(standardDir)
            }
        }
        for dir in searchDirs {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(rawCommand)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        throw MCPClientError.executableNotFound(rawCommand)
    }

    public static func makeNamespacedToolName(serverName: String, toolName: String) -> String {
        let slug = sanitizeIdentifier(serverName)
        let cleanTool = sanitizeIdentifier(toolName)
        return "mcp__\(slug)__\(cleanTool)"
    }

    private static func sanitizeIdentifier(_ raw: String) -> String {
        let lowered = raw.lowercased()
        let allowed = lowered.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" {
                return ch
            }
            return "_"
        }
        let collapsed = String(allowed)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        return collapsed.isEmpty ? "tool" : String(collapsed.prefix(48))
    }

    private static func extractNumericId(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let numVal = raw as? NSNumber { return numVal.intValue }
        if let strVal = raw as? String { return Int(strVal) }
        return nil
    }

    private static func parseSSEResponse(data: Data, expectedId: Int) -> [String: Any]? {
        let text = String(decoding: data, as: UTF8.self)
        var lastParsed: [String: Any]?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonPart = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !jsonPart.isEmpty,
                  jsonPart != "[DONE]",
                  let obj = try? JSONSerialization.jsonObject(with: Data(jsonPart.utf8)) as? [String: Any] else {
                continue
            }
            if extractNumericId(obj["id"]) == expectedId {
                return obj
            }
            lastParsed = obj
        }
        return lastParsed
    }

    private func parseToolList(response: [String: Any], config: MCPServerConfig) -> [MCPToolDescriptor] {
        guard let rawTools = response["tools"] as? [[String: Any]] else {
            return []
        }
        return rawTools.compactMap { item in
            guard let originalName = item["name"] as? String, !originalName.isEmpty else {
                return nil
            }
            let description = item["description"] as? String
            var schemaValue: JSONValue?
            if let inputSchema = item["inputSchema"],
               let schemaData = try? JSONSerialization.data(withJSONObject: inputSchema),
               let parsed = try? JSONValue.parse(from: String(decoding: schemaData, as: UTF8.self)) {
                schemaValue = parsed
            }
            let namespaced = Self.makeNamespacedToolName(serverName: config.name, toolName: originalName)
            return MCPToolDescriptor(
                serverId: config.id,
                serverName: config.name,
                originalName: originalName,
                namespacedName: namespaced,
                description: description,
                inputSchema: schemaValue
            )
        }
    }

    private func extractContentText(from result: [String: Any]) -> String {
        if let contentArray = result["content"] as? [[String: Any]] {
            let parts = contentArray.compactMap { block -> String? in
                if let text = block["text"] as? String {
                    return text
                }
                if let data = try? JSONSerialization.data(withJSONObject: block),
                   let str = String(data: data, encoding: .utf8) {
                    return str
                }
                return nil
            }
            return parts.joined(separator: "\n")
        }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return ""
    }

    private func persistConfigs() throws {
        guard let persistenceURL else { return }
        let directory = persistenceURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let sorted = configs.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
        let data = try encoder.encode(sorted)
        try data.write(to: persistenceURL, options: .atomic)
        chmod(persistenceURL.path, 0o600)
    }
}
