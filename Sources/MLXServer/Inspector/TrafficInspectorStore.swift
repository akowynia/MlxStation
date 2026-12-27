import Foundation
import MLXCore
import MLXInference

/// Timing and cache breakdown recorded for each traced inference request.
public struct TrafficTimings: Codable, Sendable, Equatable {
    public let queueMs: Double
    public let prefillMs: Double
    public let decodeMs: Double
    public let ttftMs: Double
    public let totalMs: Double
    public let cacheHitRatio: Double
    public let promptTokens: Int
    public let completionTokens: Int
    public let cachedPromptTokens: Int

    public init(
        queueMs: Double = 0.0,
        prefillMs: Double = 0.0,
        decodeMs: Double = 0.0,
        ttftMs: Double = 0.0,
        totalMs: Double = 0.0,
        cacheHitRatio: Double = 0.0,
        promptTokens: Int = 0,
        completionTokens: Int = 0,
        cachedPromptTokens: Int = 0
    ) {
        self.queueMs = max(0.0, queueMs)
        self.prefillMs = max(0.0, prefillMs)
        self.decodeMs = max(0.0, decodeMs)
        self.ttftMs = max(0.0, ttftMs)
        self.totalMs = max(0.0, totalMs)
        self.cacheHitRatio = min(1.0, max(0.0, cacheHitRatio))
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.cachedPromptTokens = max(0, cachedPromptTokens)
    }
}

/// Diagnostic trace emitted by the SLM Tool Bridge pipeline.
public struct ToolBridgeTrace: Codable, Sendable, Equatable {
    public let detectedDialect: String
    public let supportsNativeTemplate: Bool
    public let usedPromptBridge: Bool
    public let compiledPrompt: String?
    public let reasoningBlock: String?
    public let detectedTagKinds: [String]
    public let repairs: [ToolBridgeRepairTrace]
    public let hadJSONRepair: Bool

    public init(
        detectedDialect: String,
        supportsNativeTemplate: Bool,
        usedPromptBridge: Bool,
        compiledPrompt: String?,
        reasoningBlock: String?,
        detectedTagKinds: [String] = [],
        repairs: [ToolBridgeRepairTrace] = [],
        hadJSONRepair: Bool? = nil
    ) {
        self.detectedDialect = detectedDialect
        self.supportsNativeTemplate = supportsNativeTemplate
        self.usedPromptBridge = usedPromptBridge
        self.compiledPrompt = compiledPrompt
        self.reasoningBlock = reasoningBlock
        self.detectedTagKinds = detectedTagKinds
        self.repairs = repairs
        self.hadJSONRepair = hadJSONRepair ?? repairs.contains(where: \.wasRepaired)
    }
}

/// Single entry persisted in the in-memory Traffic Inspector ring buffer.
public struct TrafficTraceRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let method: String
    public let endpoint: String
    public let model: String?
    public let resolvedModel: String?
    public let routingAlias: String?
    public let usedFallbackModel: Bool
    public let statusCode: Int
    public let clientApp: String
    public let isStreaming: Bool
    public let privacyRedacted: Bool
    public let timings: TrafficTimings
    public let toolBridge: ToolBridgeTrace?
    public let errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        method: String,
        endpoint: String,
        model: String? = nil,
        resolvedModel: String? = nil,
        routingAlias: String? = nil,
        usedFallbackModel: Bool = false,
        statusCode: Int,
        clientApp: String = "api",
        isStreaming: Bool = false,
        privacyRedacted: Bool = false,
        timings: TrafficTimings = TrafficTimings(),
        toolBridge: ToolBridgeTrace? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.method = method
        self.endpoint = endpoint
        self.model = model
        self.resolvedModel = resolvedModel
        self.routingAlias = routingAlias
        self.usedFallbackModel = usedFallbackModel
        self.statusCode = statusCode
        self.clientApp = clientApp
        self.isStreaming = isStreaming
        self.privacyRedacted = privacyRedacted
        self.timings = timings
        self.toolBridge = toolBridge
        self.errorMessage = errorMessage
    }
}

/// Thread-safe in-memory circular buffer capturing inference traces with secret redaction
/// and strict privacy-mode enforcement.
public actor TrafficInspectorStore {
    public let capacity: Int
    public let maxPayloadLength: Int

    private var buffer: [TrafficTraceRecord?]
    private var headIndex: Int = 0
    private var storedCount: Int = 0

    public init(capacity: Int = 200, maxPayloadLength: Int = 16_384) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.maxPayloadLength = max(128, maxPayloadLength)
        self.buffer = Array(repeating: nil, count: safeCapacity)
    }

    public var count: Int {
        storedCount
    }

    /// Records a sanitized trace into the ring buffer.
    /// Every string field passes through SecretRedactor; privacy mode strips all content payloads.
    public func record(_ record: TrafficTraceRecord, privacyMode: Bool) {
        let sanitized = sanitize(record, privacyMode: privacyMode)
        buffer[headIndex] = sanitized
        headIndex = (headIndex + 1) % capacity
        if storedCount < capacity {
            storedCount += 1
        }
    }

    /// Returns stored traces ordered newest-first with optional filters.
    public func recentTraces(
        limit: Int = 200,
        endpoint: String? = nil,
        errorsOnly: Bool = false,
        repairedOnly: Bool = false
    ) -> [TrafficTraceRecord] {
        let safeLimit = max(0, min(limit, capacity))
        guard safeLimit > 0, storedCount > 0 else { return [] }

        let endpointFilter = endpoint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasEndpointFilter = !(endpointFilter?.isEmpty ?? true)

        var results: [TrafficTraceRecord] = []
        results.reserveCapacity(min(safeLimit, storedCount))

        for offset in 1...storedCount {
            let index = (headIndex - offset + capacity) % capacity
            guard let item = buffer[index] else { continue }

            if hasEndpointFilter, let filter = endpointFilter {
                if !item.endpoint.lowercased().contains(filter) {
                    continue
                }
            }
            if errorsOnly {
                let isError = item.statusCode >= 400 || (item.errorMessage?.isEmpty == false)
                if !isError { continue }
            }
            if repairedOnly {
                if !(item.toolBridge?.hadJSONRepair ?? false) { continue }
            }

            results.append(item)
            if results.count >= safeLimit {
                break
            }
        }

        return results
    }

    public func clear() {
        buffer = Array(repeating: nil, count: capacity)
        headIndex = 0
        storedCount = 0
    }

    private func sanitize(_ record: TrafficTraceRecord, privacyMode: Bool) -> TrafficTraceRecord {
        let redactedModel = record.model.map { SecretRedactor.redact($0, maxLength: 512) }
        let redactedResolved = record.resolvedModel.map { SecretRedactor.redact($0, maxLength: 512) }
        let redactedAlias = record.routingAlias.map { SecretRedactor.redact($0, maxLength: 256) }
        let redactedClient = SecretRedactor.redact(record.clientApp, maxLength: 128)
        let redactedError = record.errorMessage.map { SecretRedactor.redact($0, maxLength: maxPayloadLength) }

        let sanitizedBridge: ToolBridgeTrace? = record.toolBridge.map { bridge in
            if privacyMode {
                let redactedRepairs = bridge.repairs.map { repair in
                    ToolBridgeRepairTrace(
                        toolName: "[REDACTED]",
                        rawPayload: "",
                        repairedJSON: "",
                        wasRepaired: repair.wasRepaired,
                        appliedRules: repair.appliedRules
                    )
                }
                return ToolBridgeTrace(
                    detectedDialect: bridge.detectedDialect,
                    supportsNativeTemplate: bridge.supportsNativeTemplate,
                    usedPromptBridge: bridge.usedPromptBridge,
                    compiledPrompt: nil,
                    reasoningBlock: nil,
                    detectedTagKinds: bridge.detectedTagKinds,
                    repairs: redactedRepairs,
                    hadJSONRepair: bridge.hadJSONRepair
                )
            } else {
                let redactedPrompt = bridge.compiledPrompt.map {
                    SecretRedactor.redact($0, maxLength: maxPayloadLength)
                }
                let redactedReasoning = bridge.reasoningBlock.map {
                    SecretRedactor.redact($0, maxLength: maxPayloadLength)
                }
                let redactedRepairs = bridge.repairs.map { repair in
                    ToolBridgeRepairTrace(
                        toolName: repair.toolName.map { SecretRedactor.redact($0, maxLength: 256) },
                        rawPayload: SecretRedactor.redact(repair.rawPayload, maxLength: maxPayloadLength),
                        repairedJSON: SecretRedactor.redact(repair.repairedJSON, maxLength: maxPayloadLength),
                        wasRepaired: repair.wasRepaired,
                        appliedRules: repair.appliedRules
                    )
                }
                return ToolBridgeTrace(
                    detectedDialect: bridge.detectedDialect,
                    supportsNativeTemplate: bridge.supportsNativeTemplate,
                    usedPromptBridge: bridge.usedPromptBridge,
                    compiledPrompt: redactedPrompt,
                    reasoningBlock: redactedReasoning,
                    detectedTagKinds: bridge.detectedTagKinds,
                    repairs: redactedRepairs,
                    hadJSONRepair: bridge.hadJSONRepair
                )
            }
        }

        return TrafficTraceRecord(
            id: record.id,
            timestamp: record.timestamp,
            method: record.method,
            endpoint: record.endpoint,
            model: redactedModel,
            resolvedModel: redactedResolved,
            routingAlias: redactedAlias,
            usedFallbackModel: record.usedFallbackModel,
            statusCode: record.statusCode,
            clientApp: redactedClient,
            isStreaming: record.isStreaming,
            privacyRedacted: privacyMode,
            timings: record.timings,
            toolBridge: sanitizedBridge,
            errorMessage: redactedError
        )
    }
}
