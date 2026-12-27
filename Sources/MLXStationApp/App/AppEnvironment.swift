import Foundation
import Observation
import MLXCore
import MLXInference
import MLXHub
import MLXServer

@Observable
public final class AppEnvironment: @unchecked Sendable {
    public let daemon: MLXDaemon
    public var server: APIServer?
    public var engine: any InferenceEngine
    public let requestQueue: InferenceRequestQueue
    public let downloader: HFDownloader
    public let storageManager: StoragePoolManager
    public let hubClient: HFHubClient
    public let chatRepository: ChatHistoryRepository
    public let modelProfileRepository: ModelProfileRepository
    public let benchmarkRepository: BenchmarkRepository
    public let secretStore: SecretStore
    public let toolCallAuditRepository: ToolCallAuditRepository
    public let trafficInspectorStore: TrafficInspectorStore
    public let modelRouter: ModelRouter
    public let mcpClientManager: MCPClientManager
    public var routingAliases: [ModelAliasRoute] = []
    public var mcpServers: [MCPServerConfig] = []
    public var mcpStatuses: [UUID: MCPServerStatus] = [:]
    public var mcpTools: [MCPToolDescriptor] = []
    public var knowledgeCollections: [KnowledgeCollectionSummary] = []
    public var thermalSnapshot: ThermalPowerSnapshot? = nil
    public var pauseBackgroundOnThermal: Bool = true
    public var pauseBackgroundOnLowBattery: Bool = true
    public var lowBatteryThresholdPercent: Int = 25
    public var quickLauncherEnabled: Bool = true
    public var launchAgentStatus: LaunchAgentStatus? = nil
    public var loadedModelSlots: [ModelSlotEntry] = []
    public var maxConcurrentModels: Int = 3
    public var maxConcurrentRequests: Int = 4
    public var clusterConfig: ClusterConfig = ClusterConfig()
    public var clusterReachability: [UUID: String] = [:]
    public var venvStatus: PythonVenvStatus? = nil
    public var latestUpdateResult: AppUpdateCheckResult? = nil
    public var isCheckingUpdates: Bool = false
    public let updateService = AppUpdateService()
    public let pythonVenvManager = PythonVenvManager()
    public let loraTrainingService = LoRATrainingService()
    public let audioEngine: any AudioEngine = PythonAudioEngine()

    public var activeModel: String?
    public var loadedEngineType: EngineType?
    public var systemMetrics: SystemMetrics
    public var hardwareTelemetry: AppleSiliconTelemetrySnapshot? = nil
    public var hardwareTelemetryHistory: [AppleSiliconTelemetrySnapshot] = []
    public var telemetryRefreshIntervalSeconds: Double = 1.0
    public var hardwareProfile: HardwareProfile
    public let llmFitEstimator: LLMFitEstimator
    public var llmFitCatalogCount: Int
    public var llmFitLastUpdated: Date?
    public var isRefreshingLLMFit: Bool = false
    public var llmFitCalibrationFactor: Double = 1.0
    public var modelProfiles: [String: ModelProfileRecord] = [:]
    public var benchmarkRuns: [BenchmarkRunRecord] = []
    public var benchmarkResults: [BenchmarkResultRecord] = []
    public var isRunningBenchmark: Bool = false
    public var benchmarkProgress: BenchmarkProgressUpdate? = nil
    public var customOllamaPath: String {
        didSet {
            if persistUserDefaults {
                UserDefaults.standard.set(customOllamaPath, forKey: "customOllamaPath")
            }
        }
    }
    public var liveGenerationTPS: Double
    public var registeredModels: [RegisteredModelRecord]
    public var downloadQueue: [DownloadProgress] {
        Array(downloadState.activeDownloads.values)
    }

    public var serverState: ServerState
    public var downloadState: ModelDownloadState
    public var storageState: StoragePoolState
    public var modelUsage: [ModelUsageSummary]
    public var tpsHistory: [Double]
    public var lastTTFT: Double?
    public let logger: LogManager
    public var currentLanguage: AppLanguage
    public var currentLocale: Locale { currentLanguage.locale }
    public let ollamaScanner: OllamaScanner

    public var autoDownloadUpdates: Bool {
        didSet {
            if persistUserDefaults {
                UserDefaults.standard.set(autoDownloadUpdates, forKey: "autoDownloadUpdates")
            }
        }
    }
    public var selectedContextLength: Int {
        didSet {
            if persistUserDefaults {
                UserDefaults.standard.set(selectedContextLength, forKey: "selectedContextLength")
            }
        }
    }
    public var keepAliveDuration: TimeInterval {
        didSet {
            if persistUserDefaults {
                UserDefaults.standard.set(keepAliveDuration, forKey: "keepAliveDuration")
            }
        }
    }
    public var volumeWarningBanner: String?
    public var customPythonPath: String
    public var pythonEnvironmentInfo: PythonEnvironmentInfo?

    public var requireAuthOnLocalhost: Bool
    public var allowedCORSOrigins: String
    public var privacyModeEnabled: Bool
    public var retentionDays: Int
    public var hfTokenConfigured: Bool = false
    public var adminApiKeyPreview: String?
    public var inferenceApiKeyPreview: String?

    private let persistUserDefaults: Bool
    private var metricsMonitoringTask: Task<Void, Never>?
    private var hardwareMonitoringTask: Task<Void, Never>?
    private var serverTask: Task<Void, Never>?
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    private var activeBenchmarkRunner: BenchmarkRunner?
    private var activeBenchmarkTask: Task<Void, Never>?

    public static func persistedServerPort(defaults: UserDefaults = .standard) -> Int {
        let saved = defaults.integer(forKey: "serverPort")
        if ServerConfiguration.isValidPort(saved, allowPrivileged: false) {
            return saved
        }
        return ServerConfiguration.defaultPort
    }

    public init(
        daemon: MLXDaemon,
        server: APIServer? = nil,
        engine: (any InferenceEngine)? = nil,
        downloader: HFDownloader? = nil,
        hubClient: HFHubClient? = nil,
        secretStore: SecretStore? = nil,
        trafficInspectorStore: TrafficInspectorStore? = nil,
        modelRouter: ModelRouter? = nil,
        mcpClientManager: MCPClientManager? = nil,
        persistUserDefaults: Bool = true,
        portOverride: Int? = nil,
        exposeOverride: Bool? = nil
    ) {
        self.persistUserDefaults = persistUserDefaults
        self.daemon = daemon
        let resolvedSecrets = secretStore ?? SecretStore(
            baseDirectoryURL: daemon.baseDirectoryURL,
            inMemory: !persistUserDefaults
        )
        self.secretStore = resolvedSecrets
        self.toolCallAuditRepository = daemon.toolCallAuditRepository
        let resolvedInspector = trafficInspectorStore ?? server?.trafficInspectorStore ?? TrafficInspectorStore()
        self.trafficInspectorStore = resolvedInspector
        let routesURL = persistUserDefaults
            ? daemon.baseDirectoryURL.appendingPathComponent("model_routes.json")
            : nil
        let resolvedRouter = modelRouter ?? server?.modelRouter ?? ModelRouter(
            persistenceURL: routesURL,
            memoryPressureMonitor: daemon.memoryPressureMonitor
        )
        self.modelRouter = resolvedRouter
        let mcpURL = persistUserDefaults
            ? daemon.baseDirectoryURL.appendingPathComponent("mcp_servers.json")
            : nil
        self.mcpClientManager = mcpClientManager ?? MCPClientManager(persistenceURL: mcpURL)
        let effectiveHubClient = hubClient ?? HFHubClient(tokenProvider: { [resolvedSecrets] in
            try? await resolvedSecrets.get(.huggingFaceToken)
        })
        let effectiveDownloader = downloader ?? HFDownloader(
            storagePoolManager: daemon.storagePoolManager,
            volumeRepository: daemon.volumeRepository,
            hubClient: effectiveHubClient
        )
        self.downloader = effectiveDownloader
        self.storageManager = daemon.storagePoolManager
        self.hubClient = effectiveHubClient
        self.server = server
        self.requestQueue = server?.requestQueue ?? InferenceRequestQueue()
        self.engine = engine ?? server?.engine ?? InferenceEngineFactory.createAdaptiveEngine()
        self.chatRepository = ChatHistoryRepository(databaseManager: daemon.databaseManager)
        self.modelProfileRepository = daemon.modelProfileRepository
        self.benchmarkRepository = daemon.benchmarkRepository

        self.activeModel = nil
        self.loadedEngineType = .nativeSwift
        self.systemMetrics = daemon.resourceMonitor.currentMetrics()
        self.hardwareProfile = HardwareProfileDetector.detect()
        let estimator = LLMFitEstimator()
        self.llmFitEstimator = estimator
        self.llmFitCatalogCount = estimator.catalogCount
        self.llmFitLastUpdated = persistUserDefaults ? (UserDefaults.standard.object(forKey: "llmFitLastUpdated") as? Date) : nil
        self.customOllamaPath = persistUserDefaults ? (UserDefaults.standard.string(forKey: "customOllamaPath") ?? "") : ""
        self.liveGenerationTPS = 0.0
        self.registeredModels = []
        let savedExpose = exposeOverride ?? (persistUserDefaults ? UserDefaults.standard.bool(forKey: "isExposedToNetwork") : false)
        let resolvedPort: Int
        if let portOverride, ServerConfiguration.isValidPort(portOverride, allowPrivileged: true) {
            resolvedPort = portOverride
        } else if let serverPort = server?.configuration.port, ServerConfiguration.isValidPort(serverPort, allowPrivileged: true) {
            resolvedPort = serverPort
        } else if persistUserDefaults {
            resolvedPort = Self.persistedServerPort()
        } else {
            resolvedPort = ServerConfiguration.defaultPort
        }
        self.serverState = ServerState(port: resolvedPort, isExposedToNetwork: savedExpose)
        self.downloadState = ModelDownloadState()
        self.storageState = StoragePoolState()
        self.modelUsage = []
        self.tpsHistory = [0.0]
        self.lastTTFT = nil
        self.logger = LogManager()
        self.currentLanguage = .system
        self.ollamaScanner = OllamaScanner()

        self.autoDownloadUpdates = persistUserDefaults ? UserDefaults.standard.bool(forKey: "autoDownloadUpdates") : false
        let savedContextLength = persistUserDefaults ? UserDefaults.standard.integer(forKey: "selectedContextLength") : 0
        self.selectedContextLength = savedContextLength > 0 ? savedContextLength : 32768
        if persistUserDefaults, UserDefaults.standard.object(forKey: "keepAliveDuration") != nil {
            self.keepAliveDuration = UserDefaults.standard.double(forKey: "keepAliveDuration")
        } else {
            self.keepAliveDuration = 300
        }
        self.volumeWarningBanner = nil
        let savedPythonPath = persistUserDefaults ? (UserDefaults.standard.string(forKey: "customPythonPath") ?? "") : ""
        self.customPythonPath = savedPythonPath
        self.pythonEnvironmentInfo = nil

        self.requireAuthOnLocalhost = persistUserDefaults ? UserDefaults.standard.bool(forKey: "requireAuthOnLocalhost") : false
        self.allowedCORSOrigins = persistUserDefaults ? (UserDefaults.standard.string(forKey: "allowedCORSOrigins") ?? "") : ""
        self.privacyModeEnabled = persistUserDefaults ? UserDefaults.standard.bool(forKey: "privacyModeEnabled") : false
        self.retentionDays = persistUserDefaults ? UserDefaults.standard.integer(forKey: "retentionDays") : 0
    }

    public static func createDefault(
        inMemory: Bool = false,
        portOverride: Int? = nil,
        exposeOverride: Bool? = nil
    ) async throws -> AppEnvironment {
        let daemon = try await MLXDaemon(inMemoryDatabase: inMemory)

        let secretStore = SecretStore(baseDirectoryURL: daemon.baseDirectoryURL, inMemory: inMemory)
        let hubClient = HFHubClient(tokenProvider: {
            try? await secretStore.get(.huggingFaceToken)
        })
        let routesURL = inMemory ? nil : daemon.baseDirectoryURL.appendingPathComponent("model_routes.json")
        let modelRouter = ModelRouter(
            persistenceURL: routesURL,
            memoryPressureMonitor: daemon.memoryPressureMonitor
        )
        await modelRouter.loadFromDisk()
        let trafficInspectorStore = TrafficInspectorStore()
        let modelResolver = ModelResolver(
            volumeRepository: daemon.volumeRepository,
            modelRouter: modelRouter
        )
        let downloader = HFDownloader(
            storagePoolManager: daemon.storagePoolManager,
            volumeRepository: daemon.volumeRepository,
            hubClient: hubClient
        )
        let exposeToNetwork = exposeOverride ?? (inMemory ? false : UserDefaults.standard.bool(forKey: "isExposedToNetwork"))
        let resolvedPort: Int
        if let portOverride, ServerConfiguration.isValidPort(portOverride, allowPrivileged: true) {
            resolvedPort = portOverride
        } else if !inMemory {
            resolvedPort = Self.persistedServerPort()
        } else {
            resolvedPort = ServerConfiguration.defaultPort
        }
        let requireAuth = inMemory ? false : UserDefaults.standard.bool(forKey: "requireAuthOnLocalhost")
        let corsOrigins = inMemory ? [] : (UserDefaults.standard.string(forKey: "allowedCORSOrigins") ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let securityConfig = Self.makeSecurityConfiguration(
            secretStore: secretStore,
            requireAuthOnLocalhost: requireAuth,
            exposeToNetwork: exposeToNetwork,
            allowedOrigins: corsOrigins
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: resolvedPort, exposeToNetwork: exposeToNetwork),
            securityConfiguration: securityConfig,
            daemon: daemon,
            modelResolver: modelResolver,
            downloader: downloader,
            trafficInspectorStore: trafficInspectorStore,
            modelRouter: modelRouter
        )

        let env = AppEnvironment(
            daemon: daemon,
            server: server,
            downloader: downloader,
            hubClient: hubClient,
            secretStore: secretStore,
            trafficInspectorStore: trafficInspectorStore,
            modelRouter: modelRouter,
            persistUserDefaults: !inMemory,
            portOverride: resolvedPort,
            exposeOverride: exposeToNetwork
        )
        return env
    }

    public func initEnvironment() async throws {
        await modelRouter.loadFromDisk()
        if serverState.isExposedToNetwork {
            await ensureAPIKeysExist()
        }
        if server == nil {
            let modelResolver = ModelResolver(
                volumeRepository: daemon.volumeRepository,
                modelRouter: modelRouter
            )
            let config = ServerConfiguration(
                port: serverState.port,
                exposeToNetwork: serverState.isExposedToNetwork,
                keepAliveDuration: keepAliveDuration
            )
            self.server = try? await APIServer(
                configuration: config,
                securityConfiguration: currentSecurityConfiguration(),
                daemon: daemon,
                modelResolver: modelResolver,
                engine: engine,
                audioEngine: audioEngine,
                loraTrainingService: loraTrainingService,
                downloader: downloader,
                requestQueue: requestQueue,
                trafficInspectorStore: trafficInspectorStore,
                modelRouter: modelRouter,
                isPrivacyModeEnabled: { [weak self] in self?.privacyModeEnabled ?? false }
            )
        }

        await refreshSecurityState()
        await refreshRoutingAliases()
        _ = await mcpClientManager.loadConfigs()
        await refreshMCPState()
        if retentionDays > 0 {
            _ = await pruneHistoryNow()
        }

        // Load initial volumes
        await refreshVolumes()

        // Inspect Python MLX environment
        await refreshPythonEnvironment()

        // Load installed models, profiles, and benchmark history
        let llmFitCacheURL = daemon.baseDirectoryURL.appendingPathComponent("llmfit_catalog_cache.json")
        llmFitEstimator.loadCachedCatalogIfPresent(at: llmFitCacheURL)
        self.llmFitCatalogCount = llmFitEstimator.catalogCount

        await refreshModels()
        await refreshModelProfiles()
        await refreshBenchmarks()

        // Apply saved keep-alive duration and wire lifecycle callbacks
        await daemon.lifecycleManager.setKeepAliveDuration(keepAliveDuration)
        await daemon.lifecycleManager.setOnUnloadRequired { [weak self] _ in
            guard let self = self else { return }
            try? await self.engine.unloadModel()
            await MainActor.run {
                self.activeModel = nil
            }
        }
        await daemon.lifecycleManager.setOnStateChanged { [weak self] state, modelId in
            guard let self = self else { return }
            let currentEngineType = self.engine.engineType
            await MainActor.run {
                switch state {
                case .ready(let readyId, _):
                    self.activeModel = modelId ?? readyId
                    self.loadedEngineType = currentEngineType
                case .generating:
                    if let modelId {
                        self.activeModel = modelId
                        self.loadedEngineType = currentEngineType
                    }
                case .unloaded:
                    self.activeModel = nil
                case .loading, .coolingDown:
                    break
                }
            }
        }

        // Wire up memory pressure handlers
        await daemon.memoryPressureMonitor.addWarningHandler { [weak self] in
            guard let self = self else { return }
            await self.engine.clearCache()
        }
        await daemon.memoryPressureMonitor.addCriticalHandler { [weak self] in
            guard let self = self else { return }
            await self.requestQueue.cancelAll()
            await self.engine.abortGeneration()
            await self.engine.clearCache()
        }

        // Load initial model usage telemetry
        await refreshUsage()

        // Start server in background task
        startServerBackgroundTask()

        // Start live system metrics monitor
        startMetricsMonitor()

        // Inspect managed Python venv and optionally check for updates (24h throttle)
        await refreshManagedVenvStatus()
        if autoDownloadUpdates {
            await checkForUpdatesIfDue()
        }
    }

    private func startServerBackgroundTask() {
        guard let s = server else { return }
        let boundHost = s.configuration.host
        let boundPort = s.configuration.port
        serverState.markStarted(host: boundHost, port: boundPort)
        logger.info("Starting API server on \(boundHost):\(boundPort)...", subsystem: "Server")
        serverTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await s.start()
            } catch is CancellationError {
                // Graceful server shutdown or restart.
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.serverState.markFailed(error: error.localizedDescription)
                }
                self.logger.error(
                    "API server failed on \(boundHost):\(boundPort): \(error.localizedDescription)",
                    subsystem: "Server"
                )
            }
        }
    }

    private func startMetricsMonitor() {
        metricsMonitoringTask?.cancel()
        metricsMonitoringTask = Task { [weak self] in
            guard let self = self else { return }
            let stream = self.daemon.resourceMonitor.metricsStream(interval: 1.0)
            for await metrics in stream {
                if Task.isCancelled { break }
                await MainActor.run {
                    self.systemMetrics = metrics
                }
            }
        }
        startHardwareTelemetryMonitor()
    }

    public func startHardwareTelemetryMonitor() {
        hardwareMonitoringTask?.cancel()
        let interval = max(0.5, min(5.0, telemetryRefreshIntervalSeconds))
        hardwareMonitoringTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.daemon.hardwareTelemetryMonitor.stream(interval: interval, averagingWindowSeconds: 30.0)
            for await snapshot in stream {
                if Task.isCancelled { break }
                await MainActor.run {
                    self.recordHardwareTelemetrySnapshot(snapshot)
                }
            }
        }
    }

    @MainActor
    public func recordHardwareTelemetrySnapshot(_ snapshot: AppleSiliconTelemetrySnapshot) {
        self.hardwareTelemetry = snapshot
        self.hardwareTelemetryHistory.append(snapshot)
        if self.hardwareTelemetryHistory.count > 60 {
            self.hardwareTelemetryHistory.removeFirst(self.hardwareTelemetryHistory.count - 60)
        }
    }

    @MainActor
    public func setTelemetryRefreshInterval(_ seconds: Double) {
        let clamped = max(0.5, min(5.0, seconds))
        guard abs(clamped - telemetryRefreshIntervalSeconds) > 0.01 else { return }
        telemetryRefreshIntervalSeconds = clamped
        startHardwareTelemetryMonitor()
    }

    public func refreshHardwareTelemetry(averagingWindowSeconds: Double = 30.0) async {
        let snap = await daemon.hardwareTelemetryMonitor.sampleNow(averagingWindowSeconds: averagingWindowSeconds)
        await MainActor.run {
            self.recordHardwareTelemetrySnapshot(snap)
        }
    }

    public func refreshVolumes() async {
        do {
            let volumes = try await daemon.storagePoolManager.listVolumes()
            storageState.updateVolumes(volumes)
            self.volumeWarningBanner = storageState.warningBannerMessage
        } catch {
            self.volumeWarningBanner = "Failed to query storage volumes."
        }
    }

    public func refreshModels() async {
        do {
            let models = try await daemon.volumeRepository.getAllModels()
            var availableModels: [RegisteredModelRecord] = []

            for model in models {
                let isAvailable = storageState.isVolumeAvailable(id: model.storagePoolId)
                if isAvailable {
                    availableModels.append(model)
                }
            }
            self.registeredModels = models
        } catch {
            self.registeredModels = []
        }
    }

    public func refreshUsage() async {
        do {
            self.modelUsage = try await daemon.requestLogRepository.usageByModel()
        } catch {
            self.modelUsage = []
        }
        await refreshHardwareTelemetry()
    }

    public func isModelAvailable(_ model: RegisteredModelRecord) -> Bool {
        storageState.isVolumeAvailable(id: model.storagePoolId)
    }

    public func setLanguage(_ language: AppLanguage) {
        self.currentLanguage = language
        logger.info("Language changed to: \(language.displayName)", subsystem: "System")
    }

    public func compatibilityForModel(_ model: RegisteredModelRecord) -> ModelCompatibility {
        guard let volume = storageState.volumes.first(where: { $0.id == model.storagePoolId }) else {
            return ModelCompatibilityDetector.detectFromModelId(model.id)
        }
        let modelURL = volume.path.appendingPathComponent(model.relativePath)
        return ModelCompatibilityDetector.detectCompatibility(modelURL: modelURL)
    }

    public func loadModel(modelId: String, engine: EngineType? = nil) async throws {
        guard let model = registeredModels.first(where: { $0.id == modelId }) else {
            let err = MLXStationError.modelNotFound(id: modelId)
            logger.error("Failed to load model: model not registered '\(modelId)'", subsystem: "Inference")
            throw err
        }
        guard isModelAvailable(model) else {
            let err = MLXStationError.volumeUnavailable(path: model.relativePath)
            logger.error("Failed to load model: storage volume unavailable for '\(modelId)'", subsystem: "Inference")
            throw err
        }

        let volume = try await daemon.storagePoolManager.getVolume(id: model.storagePoolId)
        guard let vol = volume else {
            let err = MLXStationError.poolNotFound(id: model.storagePoolId)
            logger.error("Failed to load model: pool not found for '\(modelId)'", subsystem: "Inference")
            throw err
        }

        let modelURL = vol.path.appendingPathComponent(model.relativePath)
        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: modelURL)
        let profile = profileForModel(modelId)

        var draftURL: URL? = nil
        if let draftId = profile.draftModelId, !draftId.isEmpty {
            draftURL = try? await daemon.storagePoolManager.resolveModelPath(modelId: draftId)
        }

        var selectedEngine: EngineType
        if let explicitEngine = engine {
            selectedEngine = explicitEngine
        } else {
            switch profile.preferredEngineOption {
            case .auto:
                selectedEngine = compatibility.recommendedEngine
            case .nativeSwift:
                selectedEngine = .nativeSwift
            case .pythonMLX:
                selectedEngine = .pythonMLX
            }
        }
        if draftURL != nil || (profile.adapterPath?.isEmpty == false) {
            selectedEngine = .pythonMLX
        }

        if let detectedType = compatibility.modelType {
            logger.info("Detected architecture '\(detectedType)' for model '\(modelId)'. Selected engine: \(selectedEngine.rawValue)", subsystem: "Inference")
        } else {
            logger.info("Starting to load model '\(modelId)' with engine \(selectedEngine.rawValue)...", subsystem: "Inference")
        }

        let config = ModelConfiguration(
            modelId: modelId,
            contextLength: profile.contextLength ?? selectedContextLength,
            quantization: model.quantization,
            draftModelURL: draftURL,
            draftModelId: profile.draftModelId,
            warmupOnLoad: profile.warmupOnLoad,
            wiredMemoryLimitEnabled: profile.wiredMemoryLimitEnabled,
            promptCachingEnabled: profile.promptCachingEnabled,
            preferredEngine: selectedEngine,
            adapterPath: profile.adapterPath
        )

        let trimmedPython = customPythonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPythonURL = trimmedPython.isEmpty ? nil : URL(fileURLWithPath: trimmedPython)
        if let adaptive = self.engine as? AdaptiveInferenceEngine {
            await adaptive.setCustomPythonURL(customPythonURL)
        }

        await daemon.lifecycleManager.beginLoading(modelId: modelId)
        do {
            try await self.engine.loadModel(from: modelURL, configuration: config)
            await daemon.lifecycleManager.finishLoading(modelId: modelId)

            self.activeModel = modelId
            self.loadedEngineType = self.engine.engineType
            logger.info("Successfully loaded model '\(modelId)' into Unified Memory using \(self.engine.engineType.rawValue).", subsystem: "Inference")
        } catch {
            try? await daemon.lifecycleManager.evictCurrentModel()
            logger.error("Error loading model '\(modelId)': \(error.localizedDescription)", subsystem: "Inference")
            throw error
        }
    }

    public func unloadModel() async throws {
        let current = await daemon.lifecycleManager.currentModelId ?? activeModel
        guard let current else { return }
        logger.info("Unloading model '\(current)' from Unified Memory...", subsystem: "Inference")
        if await daemon.lifecycleManager.currentModelId != nil {
            try await daemon.lifecycleManager.evictCurrentModel()
        } else {
            try await self.engine.unloadModel()
        }
        self.activeModel = nil
        logger.info("Model '\(current)' unloaded successfully.", subsystem: "Inference")
    }

    public func startDownload(modelId: String, targetPoolId: UUID? = nil) {
        guard !downloadState.isDownloading(modelId: modelId) else { return }

        downloadState.recordDownloadStarted(modelId: modelId)
        logger.info("Starting download for model '\(modelId)'...", subsystem: "Downloader")

        let task = Task { [weak self] in
            guard let self = self else { return }
            do {
                let stream = self.downloader.downloadModel(modelId: modelId, targetPoolId: targetPoolId)
                for try await progress in stream {
                    if Task.isCancelled { break }
                    await MainActor.run {
                        self.downloadState.updateProgress(progress)
                    }
                }
                if Task.isCancelled {
                    await MainActor.run {
                        self.downloadState.markCancelled(modelId: modelId)
                        self.logger.warning("Download cancelled for model '\(modelId)'.", subsystem: "Downloader")
                    }
                } else {
                    await MainActor.run {
                        self.downloadState.markCompleted(modelId: modelId)
                        self.logger.info("Download completed successfully for model '\(modelId)'.", subsystem: "Downloader")
                    }
                    await self.refreshModels()
                    await self.refreshVolumes()
                }
            } catch {
                await MainActor.run {
                    self.downloadState.markFailed(modelId: modelId, error: error.localizedDescription)
                    self.logger.error("Download failed for model '\(modelId)': \(error.localizedDescription)", subsystem: "Downloader")
                }
            }
            _ = await MainActor.run {
                self.activeDownloadTasks.removeValue(forKey: modelId)
            }
        }
        activeDownloadTasks[modelId] = task
    }

    public func cancelDownload(modelId: String) {
        if let task = activeDownloadTasks.removeValue(forKey: modelId) {
            task.cancel()
        }
        downloadState.markCancelled(modelId: modelId)
        logger.warning("Cancelled download of '\(modelId)'.", subsystem: "Downloader")
    }

    public func deleteModel(modelId: String) async throws {
        logger.info("Deleting model '\(modelId)' from storage...", subsystem: "Storage")
        if activeModel == modelId {
            try? await unloadModel()
        }
        try await storageManager.deleteModel(id: modelId)
        logger.info("Model '\(modelId)' deleted successfully.", subsystem: "Storage")
        await refreshModels()
        await refreshVolumes()
    }

    public func moveModel(modelId: String, to targetPoolId: UUID) async throws {
        logger.info("Moving model '\(modelId)' to storage pool \(targetPoolId)...", subsystem: "Storage")
        if activeModel == modelId {
            try? await unloadModel()
        }
        try await storageManager.moveModel(id: modelId, to: targetPoolId)
        logger.info("Model '\(modelId)' moved successfully.", subsystem: "Storage")
        await refreshModels()
        await refreshVolumes()
    }

    public func copyModel(modelId: String, to targetPoolId: UUID, newId: String? = nil) async throws {
        logger.info("Copying model '\(modelId)' to storage pool \(targetPoolId)...", subsystem: "Storage")
        try await storageManager.copyModel(id: modelId, to: targetPoolId, newId: newId)
        logger.info("Model '\(modelId)' copied successfully.", subsystem: "Storage")
        await refreshModels()
        await refreshVolumes()
    }

    public func registerStoragePool(path: URL, alias: String, isDefault: Bool = false) async throws {
        try await daemon.storagePoolManager.registerPool(path: path, alias: alias, isDefault: isDefault)
        await refreshVolumes()
        await refreshModels()
    }

    public func updateContextLength(length: Int) {
        self.selectedContextLength = length
        logger.info("Updated default context length to \(length) tokens", subsystem: "Settings")
    }

    public func updateKeepAlive(duration: TimeInterval) {
        self.keepAliveDuration = duration
        Task {
            await daemon.lifecycleManager.setKeepAliveDuration(duration)
        }
        logger.info("Updated keep-alive duration to \(Int(duration))s", subsystem: "Settings")
    }

    public func setServerPort(_ newPort: Int, allowPrivileged: Bool = false) async throws {
        guard ServerConfiguration.isValidPort(newPort, allowPrivileged: allowPrivileged) else {
            let range = allowPrivileged ? ServerConfiguration.fullPortRange : ServerConfiguration.unprivilegedPortRange
            throw MLXStationError.invalidState(
                "Port must be between \(range.lowerBound) and \(range.upperBound)."
            )
        }

        if newPort == serverState.port && serverState.isRunning && serverState.lastErrorMessage == nil {
            if persistUserDefaults {
                UserDefaults.standard.set(newPort, forKey: "serverPort")
            }
            return
        }

        if newPort != serverState.port || !serverState.isRunning {
            if let probeError = ServerPortProbe.checkAvailability(host: serverState.host, port: newPort) {
                logger.error(
                    "Port \(newPort) on \(serverState.host) is unavailable: \(probeError.localizedDescription)",
                    subsystem: "Server"
                )
                throw MLXStationError.invalidState(probeError.localizedDescription)
            }
        }

        let previousPort = serverState.port
        serverState.port = newPort
        await restartServer()
        try? await Task.sleep(nanoseconds: 120_000_000)
        if let err = serverState.lastErrorMessage {
            serverState.port = previousPort
            throw MLXStationError.invalidState(err)
        }
        if persistUserDefaults {
            UserDefaults.standard.set(newPort, forKey: "serverPort")
        }
        logger.info("Server port updated to \(newPort).", subsystem: "Server")
    }

    public func setExposedToNetwork(_ exposed: Bool) async {
        if persistUserDefaults {
            UserDefaults.standard.set(exposed, forKey: "isExposedToNetwork")
        }
        if exposed {
            await ensureAPIKeysExist()
        }
        serverState.isExposedToNetwork = exposed
        await restartServer()
        logger.info("Network exposure changed to \(exposed ? "0.0.0.0" : "127.0.0.1")", subsystem: "Server")
    }

    public func restartServer() async {
        guard !serverState.isRestarting else { return }
        serverState.isRestarting = true
        serverTask?.cancel()
        if let existingTask = serverTask {
            _ = await existingTask.value
        }
        serverTask = nil
        serverState.markStopped()

        let config = ServerConfiguration(
            port: serverState.port,
            exposeToNetwork: serverState.isExposedToNetwork,
            keepAliveDuration: keepAliveDuration
        )
        let modelResolver = server?.modelResolver ?? ModelResolver(
            volumeRepository: daemon.volumeRepository,
            modelRouter: modelRouter
        )
        do {
            let newServer = try await APIServer(
                configuration: config,
                securityConfiguration: currentSecurityConfiguration(),
                daemon: daemon,
                modelResolver: modelResolver,
                engine: engine,
                audioEngine: audioEngine,
                loraTrainingService: loraTrainingService,
                downloader: downloader,
                requestQueue: requestQueue,
                trafficInspectorStore: trafficInspectorStore,
                modelRouter: modelRouter,
                isPrivacyModeEnabled: { [weak self] in self?.privacyModeEnabled ?? false }
            )
            self.server = newServer
            startServerBackgroundTask()
        } catch {
            serverState.markFailed(error: error.localizedDescription)
            logger.error("Failed to restart API server: \(error.localizedDescription)", subsystem: "Server")
        }
    }

    // MARK: - Security, Secrets & Privacy

    public static func makeSecurityConfiguration(
        secretStore: SecretStore,
        requireAuthOnLocalhost: Bool,
        exposeToNetwork: Bool,
        allowedOrigins: [String]
    ) -> SecurityConfiguration {
        SecurityConfiguration(
            requireAuthOnLocalhost: requireAuthOnLocalhost,
            exposeToNetwork: exposeToNetwork,
            allowedOrigins: allowedOrigins,
            tokenValidator: { presentedToken in
                if let adminKey = try? await secretStore.get(.apiAdminKey),
                   SecretStore.timingSafeEquals(presentedToken, adminKey) {
                    return .admin
                }
                if let infKey = try? await secretStore.get(.apiInferenceKey),
                   SecretStore.timingSafeEquals(presentedToken, infKey) {
                    return .inference
                }
                return .none
            }
        )
    }

    public func currentSecurityConfiguration() -> SecurityConfiguration {
        let parsedOrigins = allowedCORSOrigins
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Self.makeSecurityConfiguration(
            secretStore: secretStore,
            requireAuthOnLocalhost: requireAuthOnLocalhost,
            exposeToNetwork: serverState.isExposedToNetwork,
            allowedOrigins: parsedOrigins
        )
    }

    public func refreshSecurityState() async {
        let admin = try? await secretStore.get(.apiAdminKey)
        let inference = try? await secretStore.get(.apiInferenceKey)
        let hf = try? await secretStore.get(.huggingFaceToken)
        await MainActor.run {
            self.adminApiKeyPreview = SecretStore.maskedPreview(admin)
            self.inferenceApiKeyPreview = SecretStore.maskedPreview(inference)
            self.hfTokenConfigured = !(hf?.isEmpty ?? true)
        }
    }

    public func ensureAPIKeysExist() async {
        if (try? await secretStore.get(.apiAdminKey)) == nil {
            let key = SecretStore.generateSecureToken(prefix: "mlxs_adm_")
            try? await secretStore.set(key, for: .apiAdminKey)
        }
        if (try? await secretStore.get(.apiInferenceKey)) == nil {
            let key = SecretStore.generateSecureToken(prefix: "mlxs_inf_")
            try? await secretStore.set(key, for: .apiInferenceKey)
        }
        await refreshSecurityState()
    }

    @discardableResult
    public func generateOrRotateAPIKey(isAdmin: Bool) async throws -> String {
        let prefix = isAdmin ? "mlxs_adm_" : "mlxs_inf_"
        let secretKey: SecretKey = isAdmin ? .apiAdminKey : .apiInferenceKey
        let newKey = SecretStore.generateSecureToken(prefix: prefix)
        try await secretStore.set(newKey, for: secretKey)
        await refreshSecurityState()
        logger.info("Rotated \(isAdmin ? "admin" : "inference") API key.", subsystem: "Security")
        return newKey
    }

    public func getAPIKey(isAdmin: Bool) async -> String? {
        try? await secretStore.get(isAdmin ? .apiAdminKey : .apiInferenceKey)
    }

    public func saveHuggingFaceToken(_ token: String) async throws {
        try await secretStore.set(token, for: .huggingFaceToken)
        await refreshSecurityState()
        logger.info("Updated Hugging Face access token.", subsystem: "Security")
    }

    public func clearHuggingFaceToken() async throws {
        try await secretStore.delete(.huggingFaceToken)
        await refreshSecurityState()
        logger.info("Cleared Hugging Face access token.", subsystem: "Security")
    }

    public func setRequireAuthOnLocalhost(_ required: Bool) async {
        self.requireAuthOnLocalhost = required
        if persistUserDefaults {
            UserDefaults.standard.set(required, forKey: "requireAuthOnLocalhost")
        }
        if required {
            await ensureAPIKeysExist()
        }
        await restartServer()
        logger.info("Localhost API authentication \(required ? "enabled" : "disabled").", subsystem: "Security")
    }

    public func setAllowedCORSOrigins(_ origins: String) async {
        self.allowedCORSOrigins = origins
        if persistUserDefaults {
            UserDefaults.standard.set(origins, forKey: "allowedCORSOrigins")
        }
        await restartServer()
    }

    public func setPrivacyModeEnabled(_ enabled: Bool) {
        self.privacyModeEnabled = enabled
        if persistUserDefaults {
            UserDefaults.standard.set(enabled, forKey: "privacyModeEnabled")
        }
        logger.info("Privacy mode \(enabled ? "enabled" : "disabled").", subsystem: "Security")
    }

    public func setRetentionDays(_ days: Int) {
        self.retentionDays = max(0, days)
        if persistUserDefaults {
            UserDefaults.standard.set(self.retentionDays, forKey: "retentionDays")
        }
        if self.retentionDays > 0 {
            Task {
                _ = await pruneHistoryNow()
            }
        }
    }

    @discardableResult
    public func pruneHistoryNow() async -> Int {
        guard retentionDays > 0 else { return 0 }
        let chatsDeleted = (try? await chatRepository.pruneOlderThan(days: retentionDays)) ?? 0
        let logsDeleted = (try? await daemon.requestLogRepository.pruneOlderThan(days: retentionDays)) ?? 0
        let auditDeleted = (try? await toolCallAuditRepository.pruneOlderThan(days: retentionDays)) ?? 0
        let total = chatsDeleted + logsDeleted + auditDeleted
        if total > 0 {
            logger.info("Pruned \(chatsDeleted) old chat sessions, \(logsDeleted) telemetry records, and \(auditDeleted) tool audit rows.", subsystem: "Security")
        }
        return total
    }

    public func refreshPythonEnvironment() async {
        let trimmed = customPythonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let customURL = trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed)
        let info = await Task.detached(priority: .utility) {
            SubprocessManager.inspectPythonEnvironment(customURL: customURL)
        }.value
        await MainActor.run {
            self.pythonEnvironmentInfo = info
        }
    }

    public func setCustomPythonPath(_ path: String) {
        self.customPythonPath = path
        if persistUserDefaults {
            UserDefaults.standard.set(path, forKey: "customPythonPath")
        }
        SubprocessManager.clearPythonCache()
        Task {
            await refreshPythonEnvironment()
        }
    }

    public func refreshManagedVenvStatus() async {
        let status = await Task.detached(priority: .utility) {
            PythonVenvManager.inspectStatus()
        }.value
        await MainActor.run {
            self.venvStatus = status
        }
    }

    public func checkForUpdatesIfDue() async {
        let key = "lastUpdateCheckTimestamp"
        if persistUserDefaults {
            let last = UserDefaults.standard.double(forKey: key)
            if last > 0 && Date().timeIntervalSince1970 - last < 86400 {
                return
            }
        }
        _ = await checkForUpdatesNow()
    }

    @discardableResult
    public func checkForUpdatesNow() async -> AppUpdateCheckResult? {
        await MainActor.run { self.isCheckingUpdates = true }
        defer {
            Task { @MainActor in self.isCheckingUpdates = false }
        }
        do {
            let result = try await updateService.checkForUpdates()
            if persistUserDefaults {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheckTimestamp")
            }
            await MainActor.run {
                self.latestUpdateResult = result
            }
            return result
        } catch {
            logger.warning("Update check failed: \(error.localizedDescription)", subsystem: "System")
            return nil
        }
    }

    public func refreshModelProfiles() async {
        do {
            let list = try await modelProfileRepository.getAllProfiles()
            var map: [String: ModelProfileRecord] = [:]
            for item in list {
                map[item.modelId] = item
            }
            await MainActor.run {
                self.modelProfiles = map
            }
        } catch {
            // Keep existing map on error
        }
    }

    public func profileForModel(_ modelId: String) -> ModelProfileRecord {
        modelProfiles[modelId] ?? ModelProfileRecord.defaultProfile(forModelId: modelId)
    }

    public func saveModelProfile(_ profile: ModelProfileRecord) async throws {
        let sanitized = profile.sanitized()
        try await modelProfileRepository.saveProfile(sanitized)
        await MainActor.run {
            self.modelProfiles[sanitized.modelId] = sanitized
        }
        logger.info("Saved configuration profile for '\(sanitized.modelId)'.", subsystem: "Settings")
    }

    public func resetModelProfile(modelId: String) async throws {
        try await modelProfileRepository.deleteProfile(forModelId: modelId)
        _ = await MainActor.run {
            self.modelProfiles.removeValue(forKey: modelId)
        }
        logger.info("Reset configuration profile for '\(modelId)' to defaults.", subsystem: "Settings")
    }

    public func importModelDefaultsFromDisk(modelId: String) async -> ModelProfileRecord? {
        guard let url = try? await daemon.storagePoolManager.resolveModelPath(modelId: modelId) else {
            return nil
        }
        return ModelProfileRecord.fromGenerationConfig(at: url, modelId: modelId)
    }

    public func estimateLLMFit(for model: RegisteredModelRecord) -> LLMFitEstimate {
        let profile = profileForModel(model.id)
        let ctx = profile.contextLength ?? selectedContextLength
        return llmFitEstimator.estimateForCluster(
            modelId: model.id,
            sizeBytes: model.sizeBytes,
            quantization: model.quantization,
            contextLength: ctx,
            kvBits: profile.kvBits,
            localHardware: hardwareProfile,
            clusterConfig: clusterConfig,
            calibrationMultiplier: llmFitCalibrationFactor
        )
    }

    public func estimateLLMFit(for card: HFModelCard) -> LLMFitEstimate {
        return llmFitEstimator.estimateForCluster(
            modelId: card.id,
            sizeBytes: card.estimatedSizeBytes > 0 ? card.estimatedSizeBytes : nil,
            quantization: card.quantization,
            contextLength: selectedContextLength,
            localHardware: hardwareProfile,
            clusterConfig: clusterConfig,
            calibrationMultiplier: llmFitCalibrationFactor
        )
    }

    public func refreshLLMFitCatalog() async throws {
        await MainActor.run { isRefreshingLLMFit = true }
        defer {
            Task { @MainActor in self.isRefreshingLLMFit = false }
        }
        let cacheURL = daemon.baseDirectoryURL.appendingPathComponent("llmfit_catalog_cache.json")
        let count = try await llmFitEstimator.refreshFromRemote(cacheURL: cacheURL)
        let now = Date()
        if persistUserDefaults {
            UserDefaults.standard.set(now, forKey: "llmFitLastUpdated")
        }
        await MainActor.run {
            self.llmFitCatalogCount = count
            self.llmFitLastUpdated = now
        }
        logger.info("Refreshed llmfit hardware catalog (\(count) model entries).", subsystem: "System")
    }

    public func refreshBenchmarks() async {
        do {
            let runs = try await benchmarkRepository.fetchRuns(limit: 50)
            let results = try await benchmarkRepository.fetchAllResults(limit: 200)
            let cal = try await benchmarkRepository.calibrationFactor()
            await MainActor.run {
                self.benchmarkRuns = runs
                self.benchmarkResults = results
                self.llmFitCalibrationFactor = cal
            }
        } catch {
            // Ignore fetch errors
        }
    }

    public func startBenchmark(modelIds: [String], options: BenchmarkRunOptions) {
        guard !isRunningBenchmark, !modelIds.isEmpty else { return }

        let trimmedPython = customPythonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPythonURL = trimmedPython.isEmpty ? nil : URL(fileURLWithPath: trimmedPython)

        let runner = BenchmarkRunner(
            storagePoolManager: daemon.storagePoolManager,
            volumeRepository: daemon.volumeRepository,
            profileRepository: modelProfileRepository,
            benchmarkRepository: benchmarkRepository,
            lifecycleManager: daemon.lifecycleManager,
            requestQueue: requestQueue,
            resourceMonitor: daemon.resourceMonitor,
            estimator: llmFitEstimator,
            engineFactory: { engineType in
                InferenceEngineFactory.createEngine(type: engineType, pythonEnvironment: customPythonURL)
            }
        )
        self.activeBenchmarkRunner = runner
        self.isRunningBenchmark = true
        self.benchmarkProgress = nil
        let hardware = self.hardwareProfile

        activeBenchmarkTask = Task { [weak self] in
            guard let self = self else { return }
            if self.activeModel != nil {
                try? await self.unloadModel()
            }
            do {
                _ = try await runner.runBenchmark(
                    modelIds: modelIds,
                    options: options,
                    hardware: hardware,
                    onProgress: { [weak self] update in
                        Task { @MainActor in
                            self?.benchmarkProgress = update
                        }
                    }
                )
            } catch {
                self.logger.error("Benchmark run error: \(error.localizedDescription)", subsystem: "Benchmark")
            }
            await self.refreshBenchmarks()
            await MainActor.run {
                self.isRunningBenchmark = false
                self.activeBenchmarkRunner = nil
                self.activeBenchmarkTask = nil
            }
        }
    }

    public func cancelBenchmark() {
        activeBenchmarkTask?.cancel()
        Task {
            await activeBenchmarkRunner?.cancel()
        }
    }

    public func deleteBenchmarkResult(id: String) async {
        try? await benchmarkRepository.deleteResult(id: id)
        await refreshBenchmarks()
    }

    public func clearBenchmarkHistory() async {
        try? await benchmarkRepository.clearAll()
        await refreshBenchmarks()
    }

    // MARK: - Smart Routing & MCP Management

    public func refreshRoutingAliases() async {
        let routes = await modelRouter.allRoutes()
        await MainActor.run {
            self.routingAliases = routes
        }
    }

    public func saveRoutingAlias(_ route: ModelAliasRoute) async throws {
        try await modelRouter.upsertRoute(route)
        await refreshRoutingAliases()
        logger.info("Saved routing alias '\(route.alias)' -> '\(route.primaryModelId)'.", subsystem: "Routing")
    }

    public func deleteRoutingAlias(_ alias: String) async {
        _ = try? await modelRouter.deleteRoute(alias: alias)
        await refreshRoutingAliases()
        logger.info("Removed routing alias '\(alias)'.", subsystem: "Routing")
    }

    public func refreshMCPState() async {
        let servers = await mcpClientManager.allServers()
        let statuses = await mcpClientManager.serverStatuses()
        let tools = await mcpClientManager.availableTools()
        await MainActor.run {
            self.mcpServers = servers
            self.mcpStatuses = statuses
            self.mcpTools = tools
        }
    }

    public func saveMCPServer(_ config: MCPServerConfig) async throws {
        try await mcpClientManager.addOrUpdateServer(config)
        await refreshMCPState()
        logger.info("Saved MCP server '\(config.name)' (\(config.transport.rawValue)).", subsystem: "MCP")
    }

    public func deleteMCPServer(id: UUID) async {
        await mcpClientManager.removeServer(id: id)
        await refreshMCPState()
        logger.info("Removed MCP server '\(id.uuidString)'.", subsystem: "MCP")
    }

    public func connectMCPServer(id: UUID) async throws {
        let tools = try await mcpClientManager.connect(serverId: id)
        await refreshMCPState()
        logger.info("Connected MCP server '\(id.uuidString)' with \(tools.count) tools.", subsystem: "MCP")
    }

    public func disconnectMCPServer(id: UUID) async {
        await mcpClientManager.disconnect(serverId: id)
        await refreshMCPState()
    }

    public func refreshKnowledgeCollections() async {
        let collections = (try? await daemon.knowledgeBaseService.listCollections()) ?? []
        await MainActor.run {
            self.knowledgeCollections = collections
        }
    }

    public func createKnowledgeCollection(name: String, description: String = "") async throws -> KnowledgeCollectionSummary {
        let created = try await daemon.knowledgeBaseService.createCollection(name: name, description: description)
        await refreshKnowledgeCollections()
        logger.info("Created knowledge collection '\(created.name)'.", subsystem: "RAG")
        return created
    }

    public func deleteKnowledgeCollection(idOrName: String) async throws {
        _ = try await daemon.knowledgeBaseService.deleteCollection(idOrName: idOrName)
        await refreshKnowledgeCollections()
        logger.info("Deleted knowledge collection '\(idOrName)'.", subsystem: "RAG")
    }

    public func addFileToKnowledgeCollection(collectionId: String, fileURL: URL) async throws -> KnowledgeIngestResult {
        let result = try await daemon.knowledgeBaseService.ingestUserSelectedFile(collectionId: collectionId, fileURL: fileURL)
        await refreshKnowledgeCollections()
        if !privacyModeEnabled {
            logger.info("Indexed document '\(result.filename)' (\(result.status.rawValue), \(result.chunkCount) chunks).", subsystem: "RAG")
        } else {
            logger.info("Indexed document (\(result.status.rawValue), \(result.chunkCount) chunks).", subsystem: "RAG")
        }
        return result
    }

    public func queryKnowledgeCollection(collectionId: String, query: String, topK: Int = 5) async throws -> [KnowledgeSearchHit] {
        try await daemon.knowledgeBaseService.query(collectionId: collectionId, query: query, topK: topK)
    }

    public func attachLoRAAdapter(modelId: String, adapterPath: String) async throws {
        var profile = profileForModel(modelId)
        profile.adapterPath = adapterPath
        try await modelProfileRepository.saveProfile(profile)
        await MainActor.run {
            self.modelProfiles[modelId] = profile
        }
        logger.info("Attached LoRA adapter to model profile '\(modelId)'.", subsystem: "LoRA")
    }

    public func applyThermalPolicy() async {
        let policy = ThermalPowerPolicy(
            pauseOnThermalThrottling: pauseBackgroundOnThermal,
            pauseOnLowBattery: pauseBackgroundOnLowBattery,
            lowBatteryThresholdPercent: lowBatteryThresholdPercent
        )
        await daemon.thermalPowerMonitor.setPolicy(policy)
        await refreshThermalSnapshot()
    }

    public func refreshThermalSnapshot() async {
        let snap = await daemon.thermalPowerMonitor.currentSnapshot()
        await MainActor.run {
            self.thermalSnapshot = snap
        }
    }

    public func refreshLaunchAgentStatus() {
        self.launchAgentStatus = LaunchAgentManager.status()
    }

    public func installLaunchAgent() throws {
        let executablePath = ProcessInfo.processInfo.arguments[0]
        let config = LaunchAgentConfig(
            executablePath: executablePath,
            port: serverState.port,
            exposeToNetwork: serverState.isExposedToNetwork
        )
        _ = try LaunchAgentManager.install(config: config)
        refreshLaunchAgentStatus()
        logger.info("Installed headless LaunchAgent.", subsystem: "Service")
    }

    public func uninstallLaunchAgent() throws {
        try LaunchAgentManager.uninstall()
        refreshLaunchAgentStatus()
        logger.info("Uninstalled headless LaunchAgent.", subsystem: "Service")
    }

    public func refreshLoadedModelSlots() async {
        let slots = await daemon.modelSlotPool.allSlots()
        await MainActor.run {
            self.loadedModelSlots = slots
        }
    }

    public func updateConcurrencySettings() async {
        await daemon.modelSlotPool.setLimits(maxConcurrentModels: maxConcurrentModels)
        await requestQueue.setMaxConcurrentRequests(maxConcurrentRequests)
        logger.info("Updated scaling limits: maxConcurrentModels=\(maxConcurrentModels), maxConcurrentRequests=\(maxConcurrentRequests).", subsystem: "Scaling")
    }

    public func saveClusterConfig(_ config: ClusterConfig) async throws {
        try config.validate()
        await MainActor.run {
            self.clusterConfig = config
        }
        if let pythonEngine = engine as? PythonMLXEngine {
            await pythonEngine.setClusterConfig(config.isEnabled ? config : nil)
        } else if let adaptive = engine as? AdaptiveInferenceEngine {
            await adaptive.setClusterConfig(config.isEnabled ? config : nil)
        }
        logger.info("Updated distributed cluster config (enabled=\(config.isEnabled), nodes=\(config.nodes.count), backend=\(config.backend.rawValue)).", subsystem: "Cluster")
    }

    public func verifyClusterNodes() async {
        let nodes = clusterConfig.nodes
        var results: [UUID: String] = [:]
        for node in nodes {
            let status = await ClusterConfig.checkNodeReachability(node)
            results[node.id] = status.reachable ? "OK: \(status.detail)" : "ERR: \(status.detail)"
        }
        let finalResults = results
        await MainActor.run {
            self.clusterReachability = finalResults
        }
    }

    public func shutdown() async {
        activeBenchmarkTask?.cancel()
        metricsMonitoringTask?.cancel()
        metricsMonitoringTask = nil
        hardwareMonitoringTask?.cancel()
        hardwareMonitoringTask = nil
        serverTask?.cancel()
        serverTask = nil
        serverState.markStopped()
        await mcpClientManager.disconnectAll()
        await daemon.shutdown()
    }
}
