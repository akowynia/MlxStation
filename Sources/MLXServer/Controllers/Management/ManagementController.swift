import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct ManagementController: Sendable {
    private let daemon: MLXDaemon
    private let engine: any InferenceEngine
    private let requestQueue: InferenceRequestQueue

    public init(
        daemon: MLXDaemon,
        engine: any InferenceEngine,
        requestQueue: InferenceRequestQueue = InferenceRequestQueue()
    ) {
        self.daemon = daemon
        self.engine = engine
        self.requestQueue = requestQueue
    }

    public func handlePS(request: Request, context: MLXRequestContext) async throws -> Response {
        let state = await daemon.lifecycleManager.state
        let currentModel = await daemon.lifecycleManager.currentModelId
        let keepAlive = await daemon.lifecycleManager.keepAliveDuration
        let metrics = daemon.resourceMonitor.currentMetrics()

        let statusStr: String
        switch state {
        case .unloaded: statusStr = "unloaded"
        case .loading: statusStr = "loading"
        case .ready: statusStr = "ready"
        case .generating: statusStr = "generating"
        case .coolingDown: statusStr = "coolingDown"
        }

        struct LoadedModelSlotDTO: Codable {
            let model: String
            let engine: String
            let vram_bytes: Int64
            let is_pinned: Bool
            let keep_alive_remaining_seconds: Int
            let active_requests: Int
        }

        struct PSResponse: Codable {
            let model: String?
            let engine: String?
            let vram_bytes: Int64?
            let status: String
            let keep_alive_remaining_seconds: Int?
            let models: [LoadedModelSlotDTO]
        }

        let poolSlots = await daemon.modelSlotPool.allSlots()
        var slotDTOs: [LoadedModelSlotDTO] = poolSlots.map { slot in
            LoadedModelSlotDTO(
                model: slot.modelId,
                engine: slot.engineType,
                vram_bytes: slot.estimatedMemoryBytes,
                is_pinned: slot.isPinned,
                keep_alive_remaining_seconds: slot.keepAliveRemainingSeconds(),
                active_requests: slot.activeRequests
            )
        }
        if slotDTOs.isEmpty, let activeModel = currentModel {
            slotDTOs.append(LoadedModelSlotDTO(
                model: activeModel,
                engine: engine.engineType.rawValue,
                vram_bytes: Int64(metrics.appAllocatedMemoryBytes),
                is_pinned: false,
                keep_alive_remaining_seconds: Int(keepAlive),
                active_requests: state == .generating ? 1 : 0
            ))
        }

        let resp = PSResponse(
            model: currentModel ?? poolSlots.first?.modelId,
            engine: (currentModel != nil || !poolSlots.isEmpty) ? (poolSlots.first?.engineType ?? engine.engineType.rawValue) : nil,
            vram_bytes: currentModel != nil ? Int64(metrics.appAllocatedMemoryBytes) : (poolSlots.isEmpty ? 0 : poolSlots.reduce(0) { $0 + $1.estimatedMemoryBytes }),
            status: statusStr,
            keep_alive_remaining_seconds: currentModel != nil ? Int(keepAlive) : poolSlots.first?.keepAliveRemainingSeconds(),
            models: slotDTOs
        )

        let data = try JSONEncoder().encode(resp)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func handleStopPS(request: Request, context: MLXRequestContext) async throws -> Response {
        await daemon.modelSlotPool.unloadAll()
        try await daemon.lifecycleManager.evictCurrentModel()
        try await engine.unloadModel()

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        let msg = "{\"status\":\"stopped\",\"message\":\"Model unloaded successfully.\"}"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: msg)))
    }

    public func handleDeleteModel(request: Request, context: MLXRequestContext) async throws -> Response {
        var modelToDelete: String?
        if let buffer = try? await request.body.collect(upTo: 1024 * 1024) {
            struct DeleteReq: Codable {
                let name: String?
                let model: String?
            }
            if let decoded = try? JSONDecoder().decode(DeleteReq.self, from: buffer) {
                modelToDelete = decoded.name ?? decoded.model
            }
        }

        if modelToDelete == nil {
            if let query = request.uri.query {
                let items = query.components(separatedBy: "&")
                for item in items {
                    let parts = item.components(separatedBy: "=")
                    if parts.count == 2 && (parts[0] == "name" || parts[0] == "model") {
                        modelToDelete = parts[1].removingPercentEncoding
                    }
                }
            }
        }

        guard let targetModel = modelToDelete, !targetModel.isEmpty else {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .badRequest, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Missing model name\"}")))
        }

        // Evict if currently loaded
        if (await daemon.lifecycleManager.currentModelId) == targetModel {
            try? await daemon.lifecycleManager.evictCurrentModel()
            try? await engine.unloadModel()
        }

        // Delete from storage pool (removes disk files and database record)
        do {
            try await daemon.storagePoolManager.deleteModel(id: targetModel)
        } catch MLXStationError.modelNotFound {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .notFound, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Model not found\"}")))
        }

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        let msg = "{\"status\":\"success\",\"message\":\"Model deleted successfully.\"}"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: msg)))
    }

    public func handleStats(request: Request, context: MLXRequestContext) async throws -> Response {
        var daysParam: Int?
        var todayParam = false

        if let query = request.uri.query {
            let items = query.components(separatedBy: "&")
            for item in items {
                let parts = item.components(separatedBy: "=")
                if parts.count == 2 {
                    let key = parts[0]
                    let val = parts[1].removingPercentEncoding ?? parts[1]
                    if key == "days", let d = Int(val) {
                        daysParam = d
                    } else if key == "today", val == "true" {
                        todayParam = true
                    }
                }
            }
        }

        var sinceDate: Date?
        if todayParam {
            let cal = Calendar.current
            sinceDate = cal.startOfDay(for: Date())
        } else if let days = daysParam {
            sinceDate = Date().addingTimeInterval(-Double(days) * 86400)
        }

        let tokenDist = try await daemon.requestLogRepository.tokenDistribution(since: sinceDate)
        let modelUsages = try await daemon.requestLogRepository.usageByModel(since: sinceDate)
        let overallAvgTPS = try await daemon.requestLogRepository.averageTPS(since: sinceDate)

        struct ModelStatDTO: Codable {
            let model_id: String
            let request_count: Int
            let total_prompt_tokens: Int
            let total_completion_tokens: Int
            let average_tps: Double
            let max_tps: Double
        }

        struct StatsResponseDTO: Codable {
            let total_prompt_tokens: Int
            let total_completion_tokens: Int
            let total_tokens: Int
            let request_count: Int
            let average_tps: Double
            let model_stats: [ModelStatDTO]
        }

        let modelDTOs = modelUsages.map {
            ModelStatDTO(
                model_id: $0.modelId,
                request_count: $0.requestCount,
                total_prompt_tokens: $0.totalPromptTokens,
                total_completion_tokens: $0.totalCompletionTokens,
                average_tps: $0.averageTPS,
                max_tps: $0.maxTPS
            )
        }

        let responseDTO = StatsResponseDTO(
            total_prompt_tokens: tokenDist.totalPromptTokens,
            total_completion_tokens: tokenDist.totalCompletionTokens,
            total_tokens: tokenDist.totalTokens,
            request_count: tokenDist.requestCount,
            average_tps: overallAvgTPS,
            model_stats: modelDTOs
        )

        let data = try JSONEncoder().encode(responseDTO)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func handleListStorage(request: Request, context: MLXRequestContext) async throws -> Response {
        let volumes = try await daemon.storagePoolManager.listVolumes()

        struct StoragePoolDTO: Codable {
            let id: UUID
            let path: String
            let alias: String
            let is_default: Bool
            let total_space_bytes: Int64
            let free_space_bytes: Int64
            let file_system: String
            let is_available: Bool
        }

        struct StorageListDTO: Codable {
            let pools: [StoragePoolDTO]
        }

        let poolDTOs = volumes.map { v in
            StoragePoolDTO(
                id: v.id,
                path: v.path.path,
                alias: v.alias,
                is_default: v.isDefault,
                total_space_bytes: v.totalSpaceBytes,
                free_space_bytes: v.freeSpaceBytes,
                file_system: v.fileSystem,
                is_available: v.isAvailable
            )
        }

        let data = try JSONEncoder().encode(StorageListDTO(pools: poolDTOs))
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func handleAddStorage(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        struct AddStorageReq: Codable {
            let path: String
            let alias: String
            let is_default: Bool?
        }
        let req = try JSONDecoder().decode(AddStorageReq.self, from: buffer)

        let pool = try await daemon.storagePoolManager.registerPool(
            path: URL(fileURLWithPath: req.path),
            alias: req.alias,
            isDefault: req.is_default ?? false
        )

        struct StoragePoolDTO: Codable {
            let id: UUID
            let path: String
            let alias: String
            let is_default: Bool
            let total_space_bytes: Int64
            let free_space_bytes: Int64
            let file_system: String
            let is_available: Bool
        }

        let dto = StoragePoolDTO(
            id: pool.id,
            path: pool.path.path,
            alias: pool.alias,
            is_default: pool.isDefault,
            total_space_bytes: pool.totalSpaceBytes,
            free_space_bytes: pool.freeSpaceBytes,
            file_system: pool.fileSystem,
            is_available: pool.isAvailable
        )

        let data = try JSONEncoder().encode(dto)
        var outBuffer = ByteBufferAllocator().buffer(capacity: data.count)
        outBuffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: outBuffer))
    }

    public func handleSetDefaultStorage(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        struct SetDefaultReq: Codable {
            let alias: String
        }
        let req = try JSONDecoder().decode(SetDefaultReq.self, from: buffer)

        let pools = try await daemon.volumeRepository.getAllPools()
        guard let targetPool = pools.first(where: { $0.alias == req.alias }) else {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .notFound, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Pool not found\"}")))
        }

        try await daemon.volumeRepository.setDefaultPool(id: targetPool.id)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"status\":\"ok\"}")))
    }

    public func handleListBenchmarks(request: Request, context: MLXRequestContext) async throws -> Response {
        var modelFilter: String?
        if let query = request.uri.query {
            for item in query.components(separatedBy: "&") {
                let parts = item.components(separatedBy: "=")
                if parts.count == 2 && parts[0] == "model" {
                    modelFilter = parts[1].removingPercentEncoding
                }
            }
        }

        let results = try await daemon.benchmarkRepository.fetchAllResults(modelId: modelFilter, limit: 100)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(results)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func handleRunBenchmark(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        struct RunBenchReq: Codable {
            let model: String
            let suite: String?
            let iterations: Int?
            let max_tokens: Int?
            let prompt: String?
        }
        let req = try JSONDecoder().decode(RunBenchReq.self, from: buffer)
        guard !req.model.isEmpty else {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .badRequest, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Missing model\"}")))
        }

        let suite = BenchmarkSuiteType(rawValue: req.suite ?? "") ?? .quickSpeed
        let options = BenchmarkRunOptions(
            runName: "CLI Benchmark (\(req.model))",
            suiteType: suite,
            customPrompt: req.prompt ?? "",
            maxTokens: req.max_tokens ?? 128,
            iterations: req.iterations ?? 2,
            includeWarmup: true,
            useModelProfiles: true
        )

        let runner = BenchmarkRunner(
            storagePoolManager: daemon.storagePoolManager,
            volumeRepository: daemon.volumeRepository,
            profileRepository: daemon.modelProfileRepository,
            benchmarkRepository: daemon.benchmarkRepository,
            lifecycleManager: daemon.lifecycleManager,
            requestQueue: requestQueue,
            resourceMonitor: daemon.resourceMonitor,
            estimator: LLMFitEstimator(),
            engineFactory: { engineType in
                InferenceEngineFactory.createEngine(type: engineType)
            }
        )

        let (_, results) = try await runner.runBenchmark(modelIds: [req.model], options: options)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(results)
        var outBuffer = ByteBufferAllocator().buffer(capacity: data.count)
        outBuffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: outBuffer))
    }

    public func handleHardwareLLMFit(request: Request, context: MLXRequestContext) async throws -> Response {
        let hardware = HardwareProfileDetector.detect()
        let estimator = LLMFitEstimator()
        let calibration = (try? await daemon.benchmarkRepository.calibrationFactor()) ?? 1.0
        let models = try await daemon.volumeRepository.getAllModels()

        struct ModelFitDTO: Codable {
            let model_id: String
            let estimate: LLMFitEstimate
        }
        struct HardwareFitResponseDTO: Codable {
            let hardware: HardwareProfile
            let attribution: String
            let models: [ModelFitDTO]
        }

        let estimates = models.map { model in
            ModelFitDTO(
                model_id: model.id,
                estimate: estimator.estimate(
                    modelId: model.id,
                    sizeBytes: model.sizeBytes,
                    quantization: model.quantization,
                    contextLength: model.contextLength ?? 8192,
                    hardware: hardware,
                    calibrationMultiplier: calibration
                )
            )
        }

        let payload = HardwareFitResponseDTO(
            hardware: hardware,
            attribution: "AlexsJones/llmfit",
            models: estimates
        )
        let data = try JSONEncoder().encode(payload)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func handleHardwareTelemetry(request: Request, context: MLXRequestContext) async throws -> Response {
        var avgWindow: Double = 30.0
        if let query = request.uri.query {
            for item in query.components(separatedBy: "&") {
                let parts = item.components(separatedBy: "=")
                if parts.count == 2 && parts[0] == "avg",
                   let parsed = Double(parts[1].removingPercentEncoding ?? parts[1]),
                   parsed.isFinite {
                    avgWindow = max(1.0, min(300.0, parsed))
                }
            }
        }

        let snapshot = await daemon.hardwareTelemetryMonitor.sampleNow(averagingWindowSeconds: avgWindow)
        let state = await daemon.lifecycleManager.state
        let currentModel = await daemon.lifecycleManager.currentModelId
        let poolSlots = await daemon.modelSlotPool.allSlots()
        let activeRequests = poolSlots.reduce(0) { $0 + $1.activeRequests } + (state == .generating && poolSlots.isEmpty ? 1 : 0)

        struct InferenceSummaryDTO: Codable {
            let active_model: String?
            let loaded_models_count: Int
            let active_requests: Int
            let status: String
        }

        struct HardwareTelemetryDTO: Codable {
            let telemetry: AppleSiliconTelemetrySnapshot
            let inference: InferenceSummaryDTO
        }

        let statusStr: String
        switch state {
        case .unloaded: statusStr = "unloaded"
        case .loading: statusStr = "loading"
        case .ready: statusStr = "ready"
        case .generating: statusStr = "generating"
        case .coolingDown: statusStr = "coolingDown"
        }

        let loadedCount = !poolSlots.isEmpty ? poolSlots.count : (currentModel != nil ? 1 : 0)
        let payload = HardwareTelemetryDTO(
            telemetry: snapshot,
            inference: InferenceSummaryDTO(
                active_model: currentModel ?? poolSlots.first?.modelId,
                loaded_models_count: loadedCount,
                active_requests: activeRequests,
                status: statusStr
            )
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }
}
