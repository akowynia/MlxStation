import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXHub

public final class APIServer: Sendable {
    public let configuration: ServerConfiguration
    public let securityConfiguration: SecurityConfiguration
    public let daemon: MLXDaemon
    public let modelResolver: ModelResolver
    public let engine: any InferenceEngine
    public let embeddingEngine: any EmbeddingEngine
    public let audioEngine: any AudioEngine
    public let loraTrainingService: LoRATrainingService
    public let downloader: HFDownloader
    public let requestQueue: InferenceRequestQueue
    public let trafficInspectorStore: TrafficInspectorStore
    public let modelRouter: ModelRouter
    public let bonjourAdvertiser: BonjourAdvertiser
    public let isPrivacyModeEnabled: @Sendable () -> Bool

    public init(
        configuration: ServerConfiguration = ServerConfiguration(),
        securityConfiguration: SecurityConfiguration? = nil,
        daemon: MLXDaemon,
        modelResolver: ModelResolver? = nil,
        engine: (any InferenceEngine)? = nil,
        embeddingEngine: (any EmbeddingEngine)? = nil,
        audioEngine: (any AudioEngine)? = nil,
        loraTrainingService: LoRATrainingService? = nil,
        downloader: HFDownloader? = nil,
        requestQueue: InferenceRequestQueue? = nil,
        trafficInspectorStore: TrafficInspectorStore? = nil,
        modelRouter: ModelRouter? = nil,
        isPrivacyModeEnabled: @escaping @Sendable () -> Bool = { false }
    ) async throws {
        self.configuration = configuration
        self.securityConfiguration = securityConfiguration ?? SecurityConfiguration(
            exposeToNetwork: configuration.exposeToNetwork
        )
        self.daemon = daemon

        let resolvedRouter = modelRouter ?? ModelRouter(
            memoryPressureMonitor: daemon.memoryPressureMonitor
        )
        self.modelRouter = resolvedRouter

        self.modelResolver = modelResolver ?? ModelResolver(
            volumeRepository: daemon.volumeRepository,
            modelRouter: resolvedRouter
        )

        self.engine = engine ?? InferenceEngineFactory.createAdaptiveEngine()
        if let adaptive = self.engine as? AdaptiveInferenceEngine {
            await adaptive.setDiskKVCacheManager(daemon.diskKVCacheManager)
        }
        self.embeddingEngine = embeddingEngine ?? MLXSwiftEmbeddingEngine()
        self.audioEngine = audioEngine ?? PythonAudioEngine(tempBaseDirectory: daemon.baseDirectoryURL)
        self.loraTrainingService = loraTrainingService ?? LoRATrainingService()
        self.downloader = downloader ?? HFDownloader(
            storagePoolManager: daemon.storagePoolManager,
            volumeRepository: daemon.volumeRepository
        )
        self.requestQueue = requestQueue ?? InferenceRequestQueue()
        self.trafficInspectorStore = trafficInspectorStore ?? TrafficInspectorStore()
        self.bonjourAdvertiser = BonjourAdvertiser()
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func buildRouter() -> Router<MLXRequestContext> {
        let router = Router(context: MLXRequestContext.self)

        router.middlewares.add(CORSMiddleware(allowedOrigins: securityConfiguration.allowedOrigins))
        router.middlewares.add(SecurityMiddleware(configuration: securityConfiguration))
        router.middlewares.add(
            TelemetryMiddleware(
                requestLogRepository: daemon.requestLogRepository,
                lifecycleManager: daemon.lifecycleManager
            )
        )
        router.middlewares.add(
            TrafficInspectorMiddleware(
                store: trafficInspectorStore,
                isPrivacyModeEnabled: isPrivacyModeEnabled
            )
        )

        let openAIModels = OpenAIModelsController(
            volumeRepository: daemon.volumeRepository
        )
        let openAIChat = OpenAIChatController(
            modelResolver: modelResolver,
            lifecycleManager: daemon.lifecycleManager,
            storagePoolManager: daemon.storagePoolManager,
            requestLogRepository: daemon.requestLogRepository,
            engine: engine,
            requestQueue: requestQueue,
            modelProfileRepository: daemon.modelProfileRepository,
            resourceMonitor: daemon.resourceMonitor,
            toolCallAuditRepository: daemon.toolCallAuditRepository,
            trafficInspectorStore: trafficInspectorStore,
            diskKVCacheManager: daemon.diskKVCacheManager,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )
        let anthropicChat = AnthropicChatController(
            modelResolver: modelResolver,
            lifecycleManager: daemon.lifecycleManager,
            storagePoolManager: daemon.storagePoolManager,
            requestLogRepository: daemon.requestLogRepository,
            engine: engine,
            requestQueue: requestQueue,
            modelProfileRepository: daemon.modelProfileRepository,
            resourceMonitor: daemon.resourceMonitor,
            toolCallAuditRepository: daemon.toolCallAuditRepository,
            trafficInspectorStore: trafficInspectorStore,
            diskKVCacheManager: daemon.diskKVCacheManager,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )

        let ollamaTags = OllamaTagsController(
            volumeRepository: daemon.volumeRepository
        )
        let ollamaChat = OllamaChatController(
            modelResolver: modelResolver,
            lifecycleManager: daemon.lifecycleManager,
            storagePoolManager: daemon.storagePoolManager,
            requestLogRepository: daemon.requestLogRepository,
            engine: engine,
            requestQueue: requestQueue,
            modelProfileRepository: daemon.modelProfileRepository,
            resourceMonitor: daemon.resourceMonitor,
            toolCallAuditRepository: daemon.toolCallAuditRepository,
            trafficInspectorStore: trafficInspectorStore,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )
        let ollamaPull = OllamaPullController(
            downloader: downloader
        )
        let embeddings = EmbeddingsController(
            modelResolver: modelResolver,
            storagePoolManager: daemon.storagePoolManager,
            embeddingEngine: embeddingEngine
        )
        let rerank = RerankController(
            modelResolver: modelResolver,
            storagePoolManager: daemon.storagePoolManager,
            embeddingEngine: embeddingEngine
        )
        let knowledgeBase = KnowledgeBaseController(
            service: daemon.knowledgeBaseService,
            storagePoolManager: daemon.storagePoolManager,
            baseDirectoryURL: daemon.baseDirectoryURL,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )
        let audio = AudioController(audioEngine: audioEngine)
        let lora = LoRAController(
            service: loraTrainingService,
            modelResolver: modelResolver,
            storagePoolManager: daemon.storagePoolManager,
            baseDirectoryURL: daemon.baseDirectoryURL
        )
        let management = ManagementController(
            daemon: daemon,
            engine: engine,
            requestQueue: requestQueue
        )

        // Health & version endpoints
        router.get("/") { _, _ in
            Response(
                status: .ok,
                headers: [.contentType: "text/plain"],
                body: ResponseBody(byteBuffer: ByteBuffer(string: "Ollama is running"))
            )
        }
        router.get("/api/version") { _, _ in
            Response(
                status: .ok,
                headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"version\":\"0.1.30\"}"))
            )
        }

        // OpenAI compatibility endpoints
        router.get("/v1/models") { request, context in
            try await openAIModels.listModels(request: request, context: context)
        }
        router.post("/v1/chat/completions") { request, context in
            try await openAIChat.handleChat(request: request, context: context)
        }
        router.post("/v1/completions") { request, context in
            try await openAIChat.handleLegacyCompletion(request: request, context: context)
        }
        router.post("/v1/embeddings") { request, context in
            try await embeddings.handleOpenAIEmbeddings(request: request, context: context)
        }
        router.post("/v1/rerank") { request, context in
            try await rerank.handleRerank(request: request, context: context)
        }
        router.post("/v1/audio/transcriptions") { request, context in
            try await audio.handleTranscriptions(request: request, context: context)
        }
        router.post("/v1/audio/speech") { request, context in
            try await audio.handleSpeech(request: request, context: context)
        }

        // Anthropic compatibility endpoints
        router.post("/v1/messages") { request, context in
            try await anthropicChat.handleMessages(request: request, context: context)
        }

        // Ollama compatibility endpoints
        router.get("/api/tags") { request, context in
            try await ollamaTags.listTags(request: request, context: context)
        }
        router.post("/api/show") { request, context in
            try await ollamaTags.showModel(request: request, context: context)
        }
        router.post("/api/chat") { request, context in
            try await ollamaChat.handleChat(request: request, context: context)
        }
        router.post("/api/generate") { request, context in
            try await ollamaChat.handleGenerate(request: request, context: context)
        }
        router.post("/api/pull") { request, context in
            try await ollamaPull.handlePull(request: request, context: context)
        }
        router.post("/api/embed") { request, context in
            try await embeddings.handleOllamaEmbed(request: request, context: context)
        }
        router.post("/api/embeddings") { request, context in
            try await embeddings.handleOllamaLegacyEmbeddings(request: request, context: context)
        }

        // Management and CLI endpoints
        router.get("/api/ps") { request, context in
            try await management.handlePS(request: request, context: context)
        }
        router.post("/api/ps/stop") { request, context in
            try await management.handleStopPS(request: request, context: context)
        }
        router.delete("/api/delete") { request, context in
            try await management.handleDeleteModel(request: request, context: context)
        }
        router.get("/api/stats") { request, context in
            try await management.handleStats(request: request, context: context)
        }
        router.get("/api/storage") { request, context in
            try await management.handleListStorage(request: request, context: context)
        }
        router.post("/api/storage") { request, context in
            try await management.handleAddStorage(request: request, context: context)
        }
        router.post("/api/storage/default") { request, context in
            try await management.handleSetDefaultStorage(request: request, context: context)
        }
        router.get("/api/benchmarks") { request, context in
            try await management.handleListBenchmarks(request: request, context: context)
        }
        router.post("/api/benchmarks/run") { request, context in
            try await management.handleRunBenchmark(request: request, context: context)
        }
        router.get("/api/hardware/llmfit") { request, context in
            try await management.handleHardwareLLMFit(request: request, context: context)
        }
        router.get("/api/telemetry/hardware") { request, context in
            try await management.handleHardwareTelemetry(request: request, context: context)
        }

        // Knowledge base admin endpoints
        router.get("/api/kb/collections") { request, context in
            try await knowledgeBase.handleListCollections(request: request, context: context)
        }
        router.post("/api/kb/collections") { request, context in
            try await knowledgeBase.handleCreateCollection(request: request, context: context)
        }
        router.delete("/api/kb/collections/:id") { request, context in
            try await knowledgeBase.handleDeleteCollection(request: request, context: context)
        }
        router.get("/api/kb/collections/:id/documents") { request, context in
            try await knowledgeBase.handleListDocuments(request: request, context: context)
        }
        router.post("/api/kb/collections/:id/documents") { request, context in
            try await knowledgeBase.handleAddDocument(request: request, context: context)
        }
        router.post("/api/kb/collections/:id/query") { request, context in
            try await knowledgeBase.handleQuery(request: request, context: context)
        }

        // LoRA fine-tuning admin endpoints
        router.post("/api/lora/train") { request, context in
            try await lora.handleStartTrain(request: request, context: context)
        }
        router.get("/api/lora/jobs") { request, context in
            try await lora.handleListJobs(request: request, context: context)
        }
        router.post("/api/lora/fuse") { request, context in
            try await lora.handleFuse(request: request, context: context)
        }
        router.post("/api/lora/jobs/:id/cancel") { request, context in
            try await lora.handleCancelJob(request: request, context: context)
        }

        // Traffic Inspector admin endpoints
        let inspectorStore = self.trafficInspectorStore
        router.get("/api/inspector/traces") { request, _ in
            var limit = 200
            var endpointFilter: String?
            var errorsOnly = false
            var repairedOnly = false

            if let query = request.uri.query {
                for item in query.components(separatedBy: "&") {
                    let parts = item.components(separatedBy: "=")
                    guard parts.count == 2 else { continue }
                    let key = parts[0]
                    let val = parts[1].removingPercentEncoding ?? parts[1]
                    switch key {
                    case "limit":
                        if let parsed = Int(val) { limit = parsed }
                    case "endpoint":
                        if !val.isEmpty { endpointFilter = val }
                    case "errors_only":
                        errorsOnly = (val.lowercased() == "true" || val == "1")
                    case "repaired_only":
                        repairedOnly = (val.lowercased() == "true" || val == "1")
                    default:
                        break
                    }
                }
            }

            let traces = await inspectorStore.recentTraces(
                limit: limit,
                endpoint: endpointFilter,
                errorsOnly: errorsOnly,
                repairedOnly: repairedOnly
            )
            struct TracesPayload: Encodable {
                let traces: [TrafficTraceRecord]
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(TracesPayload(traces: traces))
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
        }
        router.delete("/api/inspector/traces") { _, _ in
            await inspectorStore.clear()
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(
                status: .ok,
                headers: headers,
                body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"status\":\"ok\"}"))
            )
        }

        // Smart Routing alias admin endpoints
        let routerStore = self.modelRouter
        router.get("/api/routing/aliases") { _, _ in
            let aliases = await routerStore.allRoutes()
            struct AliasesPayload: Encodable {
                let aliases: [ModelAliasRoute]
            }
            let data = try JSONEncoder().encode(AliasesPayload(aliases: aliases))
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
        }
        router.put("/api/routing/aliases") { request, context in
            let bodyBuffer = try await request.body.collect(upTo: context.maxUploadSize)
            struct UpsertAliasRequest: Decodable {
                let alias: String
                let primaryModelId: String
                let fallbackModelId: String?
                let profileOverride: RoutingProfileOverride?
                let fallbackOnMemoryWarning: Bool?
            }
            let payload = try JSONDecoder().decode(UpsertAliasRequest.self, from: bodyBuffer)
            let route = ModelAliasRoute(
                alias: payload.alias,
                primaryModelId: payload.primaryModelId,
                fallbackModelId: payload.fallbackModelId,
                profileOverride: payload.profileOverride,
                fallbackOnMemoryWarning: payload.fallbackOnMemoryWarning ?? true
            )
            do {
                try await routerStore.upsertRoute(route)
            } catch {
                let safeMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 512)
                    .replacingOccurrences(of: "\"", with: "\\\"")
                var headers = HTTPFields()
                headers[HTTPField.Name.contentType] = "application/json"
                return Response(
                    status: .badRequest,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"\(safeMessage)\"}"))
                )
            }
            let saved = await routerStore.route(forAlias: route.alias)
            let data = try JSONEncoder().encode(saved ?? route)
            var outBuffer = ByteBufferAllocator().buffer(capacity: data.count)
            outBuffer.writeBytes(data)
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: outBuffer))
        }
        router.delete("/api/routing/aliases") { request, _ in
            var aliasToDelete: String?
            if let query = request.uri.query {
                for item in query.components(separatedBy: "&") {
                    let parts = item.components(separatedBy: "=")
                    if parts.count == 2 && parts[0] == "alias" {
                        aliasToDelete = parts[1].removingPercentEncoding ?? parts[1]
                    }
                }
            }
            if aliasToDelete == nil, let bodyBuffer = try? await request.body.collect(upTo: 65_536) {
                struct DeleteAliasBody: Decodable { let alias: String }
                if let decoded = try? JSONDecoder().decode(DeleteAliasBody.self, from: bodyBuffer) {
                    aliasToDelete = decoded.alias
                }
            }
            guard let targetAlias = aliasToDelete, !targetAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                var headers = HTTPFields()
                headers[HTTPField.Name.contentType] = "application/json"
                return Response(
                    status: .badRequest,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Missing alias\"}"))
                )
            }
            let deleted = (try? await routerStore.deleteRoute(alias: targetAlias)) ?? false
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            if deleted {
                return Response(
                    status: .ok,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"status\":\"ok\"}"))
                )
            } else {
                return Response(
                    status: .notFound,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Alias not found\"}"))
                )
            }
        }

        return router
    }

    public func buildApplication() -> Application<RouterResponder<MLXRequestContext>> {
        let router = buildRouter()
        let appConfig = ApplicationConfiguration(
            address: .hostname(configuration.host, port: configuration.port),
            serverName: "MLXStation"
        )
        return Application(router: router, configuration: appConfig)
    }

    public func start() async throws {
        _ = await bonjourAdvertiser.start(
            port: configuration.port,
            securityConfiguration: securityConfiguration
        )
        let app = buildApplication()
        do {
            try await app.runService(gracefulShutdownSignals: [.sigterm, .sigint])
        } catch {
            await bonjourAdvertiser.stop()
            throw error
        }
        await bonjourAdvertiser.stop()
    }
}
