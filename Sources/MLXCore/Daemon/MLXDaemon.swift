import Foundation

public final class MLXDaemon: Sendable {
    public let baseDirectoryURL: URL
    public let databaseManager: DatabaseManager
    public let volumeRepository: VolumeRepository
    public let requestLogRepository: RequestLogRepository
    public let modelProfileRepository: ModelProfileRepository
    public let benchmarkRepository: BenchmarkRepository
    public let toolCallAuditRepository: ToolCallAuditRepository
    public let storagePoolManager: StoragePoolManager
    public let diskKVCacheManager: DiskKVCacheManager
    public let knowledgeBaseService: KnowledgeBaseService
    public let lifecycleManager: ModelLifecycleManager
    public let modelSlotPool: ModelSlotPool
    public let resourceMonitor: SystemResourceMonitor
    public let memoryPressureMonitor: MemoryPressureMonitor
    public let thermalPowerMonitor: ThermalPowerMonitor
    public let hardwareTelemetryMonitor: AppleSiliconTelemetryMonitor

    public init(
        baseDirectoryURL: URL? = nil,
        inMemoryDatabase: Bool = false,
        keepAliveDuration: TimeInterval = 300
    ) async throws {
        let baseDir = baseDirectoryURL ?? DatabaseManager.defaultDirectoryURL
        self.baseDirectoryURL = baseDir

        let fileManager = FileManager.default
        if !inMemoryDatabase {
            if !fileManager.fileExists(atPath: baseDir.path) {
                try fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
            }
        }

        let dbURL = inMemoryDatabase ? nil : baseDir.appendingPathComponent("mlx_telemetry.sqlite")
        let dbManager = try DatabaseManager(databaseURL: dbURL, inMemory: inMemoryDatabase)
        self.databaseManager = dbManager

        let volRepo = VolumeRepository(databaseManager: dbManager)
        self.volumeRepository = volRepo

        let reqRepo = RequestLogRepository(databaseManager: dbManager)
        self.requestLogRepository = reqRepo

        let profileRepo = ModelProfileRepository(databaseManager: dbManager)
        self.modelProfileRepository = profileRepo

        let benchRepo = BenchmarkRepository(databaseManager: dbManager)
        self.benchmarkRepository = benchRepo

        let auditRepo = ToolCallAuditRepository(databaseManager: dbManager)
        self.toolCallAuditRepository = auditRepo

        let poolManager = StoragePoolManager(volumeRepository: volRepo)
        self.storagePoolManager = poolManager

        self.diskKVCacheManager = DiskKVCacheManager(
            storagePoolManager: poolManager,
            fallbackDirectoryURL: baseDir.appendingPathComponent(DiskKVCacheManager.cacheSubdirectoryName, isDirectory: true)
        )

        self.knowledgeBaseService = try KnowledgeBaseService(
            databaseURL: inMemoryDatabase ? nil : baseDir.appendingPathComponent(KnowledgeBaseService.databaseFileName),
            inMemory: inMemoryDatabase,
            storagePoolManager: poolManager
        )

        let lifeManager = ModelLifecycleManager(keepAliveDuration: keepAliveDuration)
        self.lifecycleManager = lifeManager

        let slotPool = ModelSlotPool()
        self.modelSlotPool = slotPool

        self.resourceMonitor = SystemResourceMonitor()

        let memPressure = MemoryPressureMonitor()
        self.memoryPressureMonitor = memPressure

        let thermalMonitor = ThermalPowerMonitor()
        self.thermalPowerMonitor = thermalMonitor
        await thermalMonitor.start()

        self.hardwareTelemetryMonitor = AppleSiliconTelemetryMonitor()

        await memPressure.addWarningHandler { [weak lifeManager, weak slotPool] in
            if let lifeManager = lifeManager {
                let currentDuration = await lifeManager.keepAliveDuration
                let shortened = min(60.0, max(15.0, currentDuration / 2))
                await lifeManager.setKeepAliveDuration(shortened)
            }
            if let slotPool = slotPool {
                _ = await slotPool.evictOldestInactiveSlot()
            }
        }

        await memPressure.addCriticalHandler { [weak lifeManager, weak slotPool] in
            if let slotPool = slotPool {
                _ = await slotPool.evictAllUnpinned()
            }
            if let lifeManager = lifeManager {
                try? await lifeManager.evictCurrentModel()
            }
        }

        await memPressure.start()

        if !inMemoryDatabase {
            let defaultModelsDir = baseDir.appendingPathComponent("models", isDirectory: true)
            if !fileManager.fileExists(atPath: defaultModelsDir.path) {
                try fileManager.createDirectory(at: defaultModelsDir, withIntermediateDirectories: true)
            }
            let pools = try await volRepo.getAllPools()
            if pools.isEmpty {
                _ = try? await poolManager.registerPool(
                    path: defaultModelsDir,
                    alias: "Default Storage",
                    isDefault: true
                )
            }
        }
    }

    public func shutdown() async {
        await thermalPowerMonitor.stop()
        await memoryPressureMonitor.stop()
        await modelSlotPool.unloadAll()
        try? await lifecycleManager.evictCurrentModel()
        await databaseManager.shutdown()
    }
}

