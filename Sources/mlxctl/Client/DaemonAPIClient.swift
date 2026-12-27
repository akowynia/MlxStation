import Foundation
import ArgumentParser

public enum DaemonHostResolver {
    public static let defaultPort = 11434

    public static func resolve(
        host: String?,
        port: Int?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        if let port {
            guard (1...65535).contains(port) else {
                throw ValidationError("Port must be between 1 and 65535.")
            }
            if let baseHost = (host ?? environment["MLX_HOST"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !baseHost.isEmpty {
                let normalized = (baseHost.hasPrefix("http://") || baseHost.hasPrefix("https://"))
                    ? baseHost
                    : "http://" + baseHost
                if var components = URLComponents(string: normalized) {
                    components.port = port
                    if let updated = components.string {
                        return updated
                    }
                }
            }
            return "http://127.0.0.1:\(port)"
        }

        if let rawHost = host?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHost.isEmpty {
            return rawHost
        }

        if let envHost = environment["MLX_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envHost.isEmpty {
            return envHost
        }

        if let rawEnvPort = environment["MLX_PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawEnvPort.isEmpty {
            guard rawEnvPort.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsed = Int(rawEnvPort),
                  (1...65535).contains(parsed) else {
                throw ValidationError("MLX_PORT must be an integer between 1 and 65535.")
            }
            return "http://127.0.0.1:\(parsed)"
        }

        return "http://127.0.0.1:\(defaultPort)"
    }
}

public struct ChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct ChatCompletionChunkChoiceDelta: Codable, Sendable {
    public let role: String?
    public let content: String?

    public init(role: String? = nil, content: String? = nil) {
        self.role = role
        self.content = content
    }
}

public struct ChatCompletionChunkChoice: Codable, Sendable {
    public let index: Int
    public let delta: ChatCompletionChunkChoiceDelta
    public let finishReason: String?

    enum CodingKeys: String, CodingKey {
        case index
        case delta
        case finishReason = "finish_reason"
    }

    public init(index: Int = 0, delta: ChatCompletionChunkChoiceDelta, finishReason: String? = nil) {
        self.index = index
        self.delta = delta
        self.finishReason = finishReason
    }
}

public struct ChatCompletionChunk: Codable, Sendable {
    public let id: String
    public let object: String
    public let created: Int64
    public let model: String
    public let choices: [ChatCompletionChunkChoice]

    public init(
        id: String = UUID().uuidString,
        object: String = "chat.completion.chunk",
        created: Int64 = Int64(Date().timeIntervalSince1970),
        model: String,
        choices: [ChatCompletionChunkChoice]
    ) {
        self.id = id
        self.object = object
        self.created = created
        self.model = model
        self.choices = choices
    }
}

public struct OllamaModelDetails: Codable, Sendable {
    public let parentModel: String?
    public let format: String?
    public let family: String?
    public let parameterSize: String?
    public let quantizationLevel: String?

    enum CodingKeys: String, CodingKey {
        case parentModel = "parent_model"
        case format
        case family
        case parameterSize = "parameter_size"
        case quantizationLevel = "quantization_level"
    }

    public init(
        parentModel: String? = nil,
        format: String? = "gguf",
        family: String? = "mlx",
        parameterSize: String? = nil,
        quantizationLevel: String? = nil
    ) {
        self.parentModel = parentModel
        self.format = format
        self.family = family
        self.parameterSize = parameterSize
        self.quantizationLevel = quantizationLevel
    }
}

public struct OllamaModelItem: Codable, Sendable {
    public let name: String
    public let model: String?
    public let modifiedAt: String?
    public let size: Int64?
    public let digest: String?
    public let details: OllamaModelDetails?
    public let volumeAlias: String?

    enum CodingKeys: String, CodingKey {
        case name
        case model
        case modifiedAt = "modified_at"
        case size
        case digest
        case details
        case volumeAlias = "volume_alias"
    }

    public init(
        name: String,
        model: String? = nil,
        modifiedAt: String? = nil,
        size: Int64? = nil,
        digest: String? = nil,
        details: OllamaModelDetails? = nil,
        volumeAlias: String? = nil
    ) {
        self.name = name
        self.model = model
        self.modifiedAt = modifiedAt
        self.size = size
        self.digest = digest
        self.details = details
        self.volumeAlias = volumeAlias
    }
}

public struct OllamaTagsResponse: Codable, Sendable {
    public let models: [OllamaModelItem]

    public init(models: [OllamaModelItem]) {
        self.models = models
    }
}

public struct OllamaPullProgressResponse: Codable, Sendable {
    public let status: String
    public let completed: Int64?
    public let total: Int64?
    public let digest: String?

    public init(status: String, completed: Int64? = nil, total: Int64? = nil, digest: String? = nil) {
        self.status = status
        self.completed = completed
        self.total = total
        self.digest = digest
    }
}

public struct ProcessInfoResponse: Codable, Sendable {
    public let model: String?
    public let engine: String?
    public let vramBytes: Int64?
    public let status: String
    public let keepAliveRemainingSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case engine
        case vramBytes = "vram_bytes"
        case status
        case keepAliveRemainingSeconds = "keep_alive_remaining_seconds"
    }

    public init(
        model: String?,
        engine: String?,
        vramBytes: Int64?,
        status: String,
        keepAliveRemainingSeconds: Int?
    ) {
        self.model = model
        self.engine = engine
        self.vramBytes = vramBytes
        self.status = status
        self.keepAliveRemainingSeconds = keepAliveRemainingSeconds
    }
}

public struct ModelUsageStat: Codable, Sendable {
    public let modelId: String
    public let requestCount: Int
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let averageTPS: Double
    public let maxTPS: Double

    enum CodingKeys: String, CodingKey {
        case modelId = "model_id"
        case requestCount = "request_count"
        case totalPromptTokens = "total_prompt_tokens"
        case totalCompletionTokens = "total_completion_tokens"
        case averageTPS = "average_tps"
        case maxTPS = "max_tps"
    }

    public init(
        modelId: String,
        requestCount: Int,
        totalPromptTokens: Int = 0,
        totalCompletionTokens: Int = 0,
        averageTPS: Double,
        maxTPS: Double
    ) {
        self.modelId = modelId
        self.requestCount = requestCount
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.averageTPS = averageTPS
        self.maxTPS = maxTPS
    }
}

public struct StatsSummaryResponse: Codable, Sendable {
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let totalTokens: Int
    public let requestCount: Int
    public let averageTPS: Double
    public let modelStats: [ModelUsageStat]

    enum CodingKeys: String, CodingKey {
        case totalPromptTokens = "total_prompt_tokens"
        case totalCompletionTokens = "total_completion_tokens"
        case totalTokens = "total_tokens"
        case requestCount = "request_count"
        case averageTPS = "average_tps"
        case modelStats = "model_stats"
    }

    public init(
        totalPromptTokens: Int = 0,
        totalCompletionTokens: Int = 0,
        totalTokens: Int = 0,
        requestCount: Int = 0,
        averageTPS: Double = 0.0,
        modelStats: [ModelUsageStat] = []
    ) {
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.totalTokens = totalTokens
        self.requestCount = requestCount
        self.averageTPS = averageTPS
        self.modelStats = modelStats
    }
}

public struct StoragePoolSummary: Codable, Sendable {
    public let id: UUID
    public let path: String
    public let alias: String
    public let isDefault: Bool
    public let totalSpaceBytes: Int64
    public let freeSpaceBytes: Int64
    public let fileSystem: String
    public let isAvailable: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case path
        case alias
        case isDefault = "is_default"
        case totalSpaceBytes = "total_space_bytes"
        case freeSpaceBytes = "free_space_bytes"
        case fileSystem = "file_system"
        case isAvailable = "is_available"
    }

    public init(
        id: UUID,
        path: String,
        alias: String,
        isDefault: Bool,
        totalSpaceBytes: Int64,
        freeSpaceBytes: Int64,
        fileSystem: String = "APFS",
        isAvailable: Bool = true
    ) {
        self.id = id
        self.path = path
        self.alias = alias
        self.isDefault = isDefault
        self.totalSpaceBytes = totalSpaceBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.fileSystem = fileSystem
        self.isAvailable = isAvailable
    }
}

public final class DaemonAPIClient: Sendable {
    public let host: String
    public let session: URLSession
    public let apiKey: String?
    private let streamingDecoder = StreamingDecoder()

    public init(
        host: String = "http://127.0.0.1:11434",
        session: URLSession = .shared,
        apiKey: String? = nil
    ) {
        var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        if trimmed.hasSuffix("/") {
            trimmed = String(trimmed.dropLast())
        }
        self.host = trimmed
        self.session = session
        self.apiKey = apiKey ?? Self.resolveDefaultAPIKey(forHost: trimmed)
    }

    private static func resolveDefaultAPIKey(forHost hostString: String) -> String? {
        if let envKey = ProcessInfo.processInfo.environment["MLX_STATION_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return envKey
        }
        guard let url = URL(string: hostString),
              let hostName = url.host?.lowercased(),
              hostName == "127.0.0.1" || hostName == "localhost" || hostName == "::1" || hostName == "[::1]" else {
            return nil
        }
        let fallbackURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mlx-station", isDirectory: true)
            .appendingPathComponent("secrets.json")
        if let data = try? Data(contentsOf: fallbackURL),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            return dict["api_admin_key"] ?? dict["api_inference_key"]
        }
        return nil
    }

    private func makeRequest(url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public func ping() async -> Bool {
        guard let url = URL(string: "\(host)/api/version") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 2.0

        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return true
            }
            return false
        } catch {
            // Also try root endpoint
            guard let rootURL = URL(string: "\(host)/") else { return false }
            var rootReq = URLRequest(url: rootURL)
            rootReq.httpMethod = "GET"
            rootReq.timeoutInterval = 2.0
            if let (_, res) = try? await session.data(for: rootReq),
               let http = res as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return true
            }
            return false
        }
    }

    public func ensureDaemonRunning() async throws {
        let isRunning = await ping()
        guard isRunning else {
            throw DaemonConnectionError.daemonNotRunning(host: host)
        }
    }

    public func chatStream(
        model: String,
        messages: [ChatMessage],
        temperature: Double? = nil,
        maxTokens: Int? = nil
    ) -> AsyncThrowingStream<ChatCompletionChunk, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: "\(host)/v1/chat/completions") else {
                        throw DaemonConnectionError.invalidURL("\(host)/v1/chat/completions")
                    }

                    var request = makeRequest(url: url, method: "POST")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("mlxctl", forHTTPHeaderField: "User-Agent")

                    struct RequestBody: Codable {
                        let model: String
                        let messages: [ChatMessage]
                        let stream: Bool
                        let temperature: Double?
                        let max_tokens: Int?
                    }

                    let payload = RequestBody(
                        model: model,
                        messages: messages,
                        stream: true,
                        temperature: temperature,
                        max_tokens: maxTokens
                    )
                    request.httpBody = try JSONEncoder().encode(payload)

                    let (asyncBytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw DaemonConnectionError.serverError(message: "Invalid HTTP response received")
                    }

                    guard (200...299).contains(http.statusCode) else {
                        var bodyText = ""
                        for try await byte in asyncBytes {
                            bodyText.append(Character(UnicodeScalar(byte)))
                            if bodyText.count > 500 { break }
                        }
                        throw DaemonConnectionError.httpError(statusCode: http.statusCode, message: bodyText)
                    }

                    let byteStream = AsyncThrowingStream<[UInt8], any Error> { byteContinuation in
                        let byteTask = Task {
                            do {
                                var buffer: [UInt8] = []
                                buffer.reserveCapacity(512)
                                for try await byte in asyncBytes {
                                    buffer.append(byte)
                                    if byte == UInt8(ascii: "\n") {
                                        byteContinuation.yield(buffer)
                                        buffer.removeAll(keepingCapacity: true)
                                    }
                                }
                                if !buffer.isEmpty {
                                    byteContinuation.yield(buffer)
                                }
                                byteContinuation.finish()
                            } catch {
                                byteContinuation.finish(throwing: error)
                            }
                        }
                        byteContinuation.onTermination = { _ in byteTask.cancel() }
                    }

                    let decodedStream = streamingDecoder.decodeSSE(from: byteStream, as: ChatCompletionChunk.self)
                    for try await chunk in decodedStream {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func pullModelStream(
        name: String,
        storage: String? = nil,
        engine: String? = nil
    ) -> AsyncThrowingStream<OllamaPullProgressResponse, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: "\(host)/api/pull") else {
                        throw DaemonConnectionError.invalidURL("\(host)/api/pull")
                    }

                    var request = makeRequest(url: url, method: "POST")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")

                    struct PullPayload: Codable {
                        let name: String
                        let stream: Bool
                        let storage: String?
                        let engine: String?
                    }

                    let payload = PullPayload(name: name, stream: true, storage: storage, engine: engine)
                    request.httpBody = try JSONEncoder().encode(payload)

                    let (asyncBytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw DaemonConnectionError.serverError(message: "Invalid HTTP response received")
                    }

                    guard (200...299).contains(http.statusCode) else {
                        var bodyText = ""
                        for try await byte in asyncBytes {
                            bodyText.append(Character(UnicodeScalar(byte)))
                            if bodyText.count > 500 { break }
                        }
                        throw DaemonConnectionError.httpError(statusCode: http.statusCode, message: bodyText)
                    }

                    let byteStream = AsyncThrowingStream<[UInt8], any Error> { byteContinuation in
                        let byteTask = Task {
                            do {
                                var buffer: [UInt8] = []
                                buffer.reserveCapacity(512)
                                for try await byte in asyncBytes {
                                    buffer.append(byte)
                                    if byte == UInt8(ascii: "\n") {
                                        byteContinuation.yield(buffer)
                                        buffer.removeAll(keepingCapacity: true)
                                    }
                                }
                                if !buffer.isEmpty {
                                    byteContinuation.yield(buffer)
                                }
                                byteContinuation.finish()
                            } catch {
                                byteContinuation.finish(throwing: error)
                            }
                        }
                        byteContinuation.onTermination = { _ in byteTask.cancel() }
                    }

                    let decodedStream = streamingDecoder.decodeNDJSON(from: byteStream, as: OllamaPullProgressResponse.self)
                    for try await chunk in decodedStream {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func listModels() async throws -> [OllamaModelItem] {
        guard let url = URL(string: "\(host)/api/tags") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/tags")
        }

        let request = makeRequest(url: url, method: "GET")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: "Failed to fetch model list")
        }

        do {
            let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
            return decoded.models
        } catch {
            throw DaemonConnectionError.decodingError(message: error.localizedDescription)
        }
    }

    public func getProcessInfo() async throws -> ProcessInfoResponse {
        guard let url = URL(string: "\(host)/api/ps") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/ps")
        }

        let request = makeRequest(url: url, method: "GET")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: "Failed to query process status")
        }

        do {
            return try JSONDecoder().decode(ProcessInfoResponse.self, from: data)
        } catch {
            throw DaemonConnectionError.decodingError(message: error.localizedDescription)
        }
    }

    public func stopActiveModel() async throws -> Bool {
        guard let url = URL(string: "\(host)/api/ps/stop") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/ps/stop")
        }

        let request = makeRequest(url: url, method: "POST")

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return false
        }
        return true
    }

    public func removeModel(name: String) async throws -> Bool {
        guard let url = URL(string: "\(host)/api/delete") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/delete")
        }

        var request = makeRequest(url: url, method: "DELETE")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        struct DeletePayload: Codable {
            let name: String
        }
        request.httpBody = try JSONEncoder().encode(DeletePayload(name: name))

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            let body = String(data: data, encoding: .utf8) ?? "Failed to remove model"
            throw DaemonConnectionError.httpError(statusCode: code, message: body)
        }
        return true
    }

    public func getStats(days: Int? = nil, today: Bool? = nil) async throws -> StatsSummaryResponse {
        var components = URLComponents(string: "\(host)/api/stats")
        var queryItems: [URLQueryItem] = []
        if let days = days {
            queryItems.append(URLQueryItem(name: "days", value: String(days)))
        }
        if let today = today, today {
            queryItems.append(URLQueryItem(name: "today", value: "true"))
        }
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }

        guard let url = components?.url else {
            throw DaemonConnectionError.invalidURL("\(host)/api/stats")
        }

        let request = makeRequest(url: url, method: "GET")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: "Failed to fetch statistics")
        }

        do {
            return try JSONDecoder().decode(StatsSummaryResponse.self, from: data)
        } catch {
            throw DaemonConnectionError.decodingError(message: error.localizedDescription)
        }
    }

    public func listStorage() async throws -> [StoragePoolSummary] {
        guard let url = URL(string: "\(host)/api/storage") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/storage")
        }

        let request = makeRequest(url: url, method: "GET")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: "Failed to list storage pools")
        }

        do {
            struct StorageListResponse: Codable {
                let pools: [StoragePoolSummary]
            }
            return try JSONDecoder().decode(StorageListResponse.self, from: data).pools
        } catch {
            throw DaemonConnectionError.decodingError(message: error.localizedDescription)
        }
    }

    public func addStorage(path: String, alias: String, isDefault: Bool = false) async throws -> StoragePoolSummary {
        guard let url = URL(string: "\(host)/api/storage") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/storage")
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        struct AddStoragePayload: Codable {
            let path: String
            let alias: String
            let is_default: Bool
        }

        let payload = AddStoragePayload(path: path, alias: alias, is_default: isDefault)
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            let body = String(data: data, encoding: .utf8) ?? "Failed to add storage pool"
            throw DaemonConnectionError.httpError(statusCode: code, message: body)
        }

        return try JSONDecoder().decode(StoragePoolSummary.self, from: data)
    }

    public func setDefaultStorage(alias: String) async throws -> Bool {
        guard let url = URL(string: "\(host)/api/storage/default") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/storage/default")
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        struct SetDefaultPayload: Codable {
            let alias: String
        }
        request.httpBody = try JSONEncoder().encode(SetDefaultPayload(alias: alias))

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return false
        }
        return true
    }

    public struct BenchmarkSummaryDTO: Codable, Sendable {
        public let id: String
        public let run_id: String
        public let model_id: String
        public let engine_type: String
        public let profile_label: String
        public let load_time_ms: Double
        public let ttft_ms: Double
        public let prompt_tokens: Int
        public let prompt_eval_tps: Double
        public let completion_tokens: Int
        public let generation_tps: Double
        public let inter_token_latency_ms: Double
        public let peak_memory_bytes: Int64
        public let cached_prompt_tokens: Int
        public let llmfit_estimated_tps: Double?
        public let llmfit_fit_tier: String?
        public let status: String
        public let error_message: String?
    }

    public func listBenchmarks(model: String? = nil) async throws -> [BenchmarkSummaryDTO] {
        var components = URLComponents(string: "\(host)/api/benchmarks")
        if let model, !model.isEmpty {
            components?.queryItems = [URLQueryItem(name: "model", value: model)]
        }
        guard let url = components?.url else {
            throw DaemonConnectionError.invalidURL("\(host)/api/benchmarks")
        }
        let request = makeRequest(url: url, method: "GET")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: "Failed to fetch benchmark results")
        }
        return try JSONDecoder().decode([BenchmarkSummaryDTO].self, from: data)
    }

    public func runBenchmark(
        model: String,
        suite: String = "quick_speed",
        iterations: Int = 2,
        maxTokens: Int = 128
    ) async throws -> [BenchmarkSummaryDTO] {
        guard let url = URL(string: "\(host)/api/benchmarks/run") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/benchmarks/run")
        }
        var request = makeRequest(url: url, method: "POST")
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        struct RunPayload: Codable {
            let model: String
            let suite: String
            let iterations: Int
            let max_tokens: Int
        }
        request.httpBody = try JSONEncoder().encode(RunPayload(model: model, suite: suite, iterations: iterations, max_tokens: maxTokens))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            let body = String(data: data, encoding: .utf8) ?? "Benchmark execution failed"
            throw DaemonConnectionError.httpError(statusCode: code, message: body)
        }
        return try JSONDecoder().decode([BenchmarkSummaryDTO].self, from: data)
    }

    // MARK: - Knowledge Base (Local RAG)

    public struct KBCollectionDTO: Codable, Sendable {
        public let id: String
        public let name: String
        public let description: String
        public let embeddingModel: String?
        public let documentCount: Int
        public let chunkCount: Int
    }

    public struct KBIngestResultDTO: Codable, Sendable {
        public let documentId: String
        public let collectionId: String
        public let filename: String
        public let status: String
        public let chunkCount: Int
        public let contentSHA256: String
    }

    public struct KBQueryHitDTO: Codable, Sendable {
        public let chunkId: String
        public let documentId: String
        public let filename: String
        public let heading: String?
        public let snippet: String
        public let rrfScore: Double
        public let ftsRank: Int?
        public let vectorScore: Float?
        public let vectorRank: Int?
    }

    public func listKBCollections() async throws -> [KBCollectionDTO] {
        guard let url = URL(string: "\(host)/api/kb/collections") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/kb/collections")
        }
        let request = makeRequest(url: url, method: "GET")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: String(data: data, encoding: .utf8) ?? "Failed to list collections")
        }
        struct Wrapper: Codable { let collections: [KBCollectionDTO] }
        let decoder = JSONDecoder()
        return try decoder.decode(Wrapper.self, from: data).collections
    }

    public func createKBCollection(name: String, description: String = "") async throws -> KBCollectionDTO {
        guard let url = URL(string: "\(host)/api/kb/collections") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/kb/collections")
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct Payload: Codable {
            let name: String
            let description: String
        }
        request.httpBody = try JSONEncoder().encode(Payload(name: name, description: description))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: String(data: data, encoding: .utf8) ?? "Failed to create collection")
        }
        return try JSONDecoder().decode(KBCollectionDTO.self, from: data)
    }

    public func deleteKBCollection(idOrName: String) async throws {
        guard let encoded = idOrName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(host)/api/kb/collections/\(encoded)") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/kb/collections/\(idOrName)")
        }
        let request = makeRequest(url: url, method: "DELETE")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: String(data: data, encoding: .utf8) ?? "Failed to delete collection")
        }
    }

    public func addKBDocument(
        collectionIdOrName: String,
        filename: String,
        content: String? = nil,
        contentBase64: String? = nil,
        path: String? = nil
    ) async throws -> KBIngestResultDTO {
        guard let encoded = collectionIdOrName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(host)/api/kb/collections/\(encoded)/documents") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/kb/collections/\(collectionIdOrName)/documents")
        }
        var request = makeRequest(url: url, method: "POST")
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct Payload: Codable {
            let filename: String?
            let content: String?
            let content_base64: String?
            let path: String?
        }
        request.httpBody = try JSONEncoder().encode(
            Payload(filename: filename, content: content, content_base64: contentBase64, path: path)
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: String(data: data, encoding: .utf8) ?? "Failed to add document")
        }
        return try JSONDecoder().decode(KBIngestResultDTO.self, from: data)
    }

    public func queryKBCollection(
        collectionIdOrName: String,
        query: String,
        topK: Int = 5
    ) async throws -> [KBQueryHitDTO] {
        guard let encoded = collectionIdOrName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(host)/api/kb/collections/\(encoded)/query") else {
            throw DaemonConnectionError.invalidURL("\(host)/api/kb/collections/\(collectionIdOrName)/query")
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct Payload: Codable {
            let query: String
            let top_k: Int
        }
        request.httpBody = try JSONEncoder().encode(Payload(query: query, top_k: topK))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(statusCode: code, message: String(data: data, encoding: .utf8) ?? "Failed to query collection")
        }
        struct Wrapper: Codable { let results: [KBQueryHitDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: data).results
    }

    // MARK: - Hardware Telemetry

    public struct InferenceTelemetrySummaryDTO: Codable, Sendable {
        public let activeModel: String?
        public let loadedModelsCount: Int
        public let activeRequests: Int
        public let status: String

        enum CodingKeys: String, CodingKey {
            case activeModel = "active_model"
            case loadedModelsCount = "loaded_models_count"
            case activeRequests = "active_requests"
            case status
        }
    }

    public func getHardwareTelemetryData(avgWindowSeconds: Double? = nil) async throws -> Data {
        var urlString = "\(host)/api/telemetry/hardware"
        if let avg = avgWindowSeconds {
            urlString += "?avg=\(Int(avg.rounded()))"
        }
        guard let url = URL(string: urlString) else {
            throw DaemonConnectionError.invalidURL(urlString)
        }
        let request = makeRequest(url: url, method: "GET")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            throw DaemonConnectionError.httpError(
                statusCode: code,
                message: String(data: data, encoding: .utf8) ?? "Failed to fetch hardware telemetry"
            )
        }
        return data
    }
}
