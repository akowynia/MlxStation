import Foundation

public struct ModelSlotEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { modelId }
    public let modelId: String
    public let engineType: String
    public let estimatedMemoryBytes: Int64
    public var isPinned: Bool
    public let loadedAt: Date
    public var lastUsedAt: Date
    public var keepAliveDuration: TimeInterval
    public var activeRequests: Int

    public init(
        modelId: String,
        engineType: String,
        estimatedMemoryBytes: Int64,
        isPinned: Bool = false,
        loadedAt: Date = Date(),
        lastUsedAt: Date = Date(),
        keepAliveDuration: TimeInterval = 300,
        activeRequests: Int = 0
    ) {
        self.modelId = modelId
        self.engineType = engineType
        self.estimatedMemoryBytes = max(0, estimatedMemoryBytes)
        self.isPinned = isPinned
        self.loadedAt = loadedAt
        self.lastUsedAt = lastUsedAt
        self.keepAliveDuration = keepAliveDuration
        self.activeRequests = max(0, activeRequests)
    }

    public func keepAliveRemainingSeconds(now: Date = Date()) -> Int {
        if isPinned || activeRequests > 0 {
            return max(0, Int(keepAliveDuration))
        }
        let elapsed = now.timeIntervalSince(lastUsedAt)
        return max(0, Int(keepAliveDuration - elapsed))
    }
}

public actor ModelSlotPool {
    public private(set) var maxConcurrentModels: Int
    public private(set) var memoryBudgetBytes: Int64

    private var slots: [String: ModelSlotEntry] = [:]
    private var onSlotEvicted: (@Sendable (String) async -> Void)?

    public init(
        maxConcurrentModels: Int = 3,
        memoryBudgetBytes: Int64? = nil
    ) {
        self.maxConcurrentModels = max(1, min(16, maxConcurrentModels))
        if let explicit = memoryBudgetBytes, explicit > 0 {
            self.memoryBudgetBytes = explicit
        } else {
            self.memoryBudgetBytes = Int64(HardwareProfileDetector.detect().usableVRAMBytes)
        }
    }

    public func setLimits(maxConcurrentModels: Int? = nil, memoryBudgetBytes: Int64? = nil) {
        if let maxModels = maxConcurrentModels {
            self.maxConcurrentModels = max(1, min(16, maxModels))
        }
        if let budget = memoryBudgetBytes, budget > 0 {
            self.memoryBudgetBytes = budget
        }
    }

    public func setOnSlotEvicted(_ handler: (@Sendable (String) async -> Void)?) {
        self.onSlotEvicted = handler
    }

    public func allSlots() -> [ModelSlotEntry] {
        Array(slots.values).sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    public func slot(for modelId: String) -> ModelSlotEntry? {
        slots[modelId]
    }

    public func totalAllocatedBytes() -> Int64 {
        slots.values.reduce(0) { $0 + $1.estimatedMemoryBytes }
    }

    /// Registers a model in the slot pool, evicting the oldest unpinned inactive LRU slots
    /// whenever the slot cap or memory budget would be exceeded.
    @discardableResult
    public func registerLoad(
        modelId: String,
        engineType: String,
        estimatedMemoryBytes: Int64,
        isPinned: Bool = false,
        keepAliveDuration: TimeInterval = 300
    ) async throws -> [String] {
        let now = Date()
        if var existing = slots[modelId] {
            existing.lastUsedAt = now
            existing.isPinned = isPinned
            existing.keepAliveDuration = keepAliveDuration
            slots[modelId] = existing
            return []
        }

        let safeMemory = max(0, estimatedMemoryBytes)
        var evicted: [String] = []

        while (totalAllocatedBytes() + safeMemory > memoryBudgetBytes) || (slots.count >= maxConcurrentModels) {
            guard let victimId = oldestInactiveUnpinnedId() else {
                throw MLXStationError.invalidState(
                    "Memory budget exceeded: unable to evict enough unpinned model slots"
                )
            }
            slots.removeValue(forKey: victimId)
            evicted.append(victimId)
            if let handler = onSlotEvicted {
                await handler(victimId)
            }
        }

        slots[modelId] = ModelSlotEntry(
            modelId: modelId,
            engineType: engineType,
            estimatedMemoryBytes: safeMemory,
            isPinned: isPinned,
            loadedAt: now,
            lastUsedAt: now,
            keepAliveDuration: keepAliveDuration,
            activeRequests: 0
        )

        return evicted
    }

    public func setPinned(modelId: String, isPinned: Bool) {
        guard var entry = slots[modelId] else { return }
        entry.isPinned = isPinned
        entry.lastUsedAt = Date()
        slots[modelId] = entry
    }

    public func touch(modelId: String) {
        guard var entry = slots[modelId] else { return }
        entry.lastUsedAt = Date()
        slots[modelId] = entry
    }

    public func beginRequest(modelId: String) {
        guard var entry = slots[modelId] else { return }
        entry.activeRequests += 1
        entry.lastUsedAt = Date()
        slots[modelId] = entry
    }

    public func endRequest(modelId: String) {
        guard var entry = slots[modelId] else { return }
        entry.activeRequests = max(0, entry.activeRequests - 1)
        entry.lastUsedAt = Date()
        slots[modelId] = entry
    }

    @discardableResult
    public func unloadSlot(modelId: String) async -> Bool {
        guard slots.removeValue(forKey: modelId) != nil else {
            return false
        }
        if let handler = onSlotEvicted {
            await handler(modelId)
        }
        return true
    }

    public func unloadAll() async {
        let ids = Array(slots.keys)
        slots.removeAll()
        if let handler = onSlotEvicted {
            for id in ids {
                await handler(id)
            }
        }
    }

    @discardableResult
    public func evictOldestInactiveSlot() async -> String? {
        guard let victimId = oldestInactiveUnpinnedId() else {
            return nil
        }
        slots.removeValue(forKey: victimId)
        if let handler = onSlotEvicted {
            await handler(victimId)
        }
        return victimId
    }

    @discardableResult
    public func evictAllUnpinned() async -> [String] {
        let victims = slots.values
            .filter { !$0.isPinned && $0.activeRequests == 0 }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }
            .map(\.modelId)
        for victim in victims {
            slots.removeValue(forKey: victim)
            if let handler = onSlotEvicted {
                await handler(victim)
            }
        }
        return victims
    }

    private func oldestInactiveUnpinnedId() -> String? {
        slots.values
            .filter { !$0.isPinned && $0.activeRequests == 0 }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }
            .first?.modelId
    }
}
