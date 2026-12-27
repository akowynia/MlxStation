import Foundation
import Hummingbird
import Logging
import NIOCore

/// Synchronized per-request accumulator populated by inference controllers and read by TrafficInspectorMiddleware.
public final class TrafficTraceCollector: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var model: String?
        public var resolvedModel: String?
        public var routingAlias: String?
        public var usedFallbackModel: Bool
        public var isStreaming: Bool
        public var timings: TrafficTimings?
        public var toolBridge: ToolBridgeTrace?
        public var errorMessage: String?
        public var deferredToStream: Bool

        public init(
            model: String? = nil,
            resolvedModel: String? = nil,
            routingAlias: String? = nil,
            usedFallbackModel: Bool = false,
            isStreaming: Bool = false,
            timings: TrafficTimings? = nil,
            toolBridge: ToolBridgeTrace? = nil,
            errorMessage: String? = nil,
            deferredToStream: Bool = false
        ) {
            self.model = model
            self.resolvedModel = resolvedModel
            self.routingAlias = routingAlias
            self.usedFallbackModel = usedFallbackModel
            self.isStreaming = isStreaming
            self.timings = timings
            self.toolBridge = toolBridge
            self.errorMessage = errorMessage
            self.deferredToStream = deferredToStream
        }
    }

    private let lock = NSLock()
    private var state = Snapshot()

    public init() {}

    public func updateMetadata(
        model: String? = nil,
        resolvedModel: String? = nil,
        routingAlias: String? = nil,
        usedFallbackModel: Bool? = nil,
        isStreaming: Bool? = nil
    ) {
        lock.lock()
        if let model { state.model = model }
        if let resolvedModel { state.resolvedModel = resolvedModel }
        if let routingAlias { state.routingAlias = routingAlias }
        if let usedFallbackModel { state.usedFallbackModel = usedFallbackModel }
        if let isStreaming { state.isStreaming = isStreaming }
        lock.unlock()
    }

    public func setTimings(_ timings: TrafficTimings) {
        lock.lock()
        state.timings = timings
        lock.unlock()
    }

    public func setToolBridge(_ trace: ToolBridgeTrace?) {
        lock.lock()
        state.toolBridge = trace
        lock.unlock()
    }

    public func setErrorMessage(_ message: String?) {
        lock.lock()
        state.errorMessage = message
        lock.unlock()
    }

    public func markDeferredToStream() {
        lock.lock()
        state.deferredToStream = true
        lock.unlock()
    }

    public func snapshot() -> Snapshot {
        lock.lock()
        let copy = state
        lock.unlock()
        return copy
    }
}

public struct MLXRequestContext: RequestContext {
    public var coreContext: CoreRequestContextStorage
    public var clientApp: String
    public var requestStartTime: Date
    public var authenticatedRole: APIKeyRole
    public var traceCollector: TrafficTraceCollector?

    public init(source: Source) {
        self.coreContext = .init(source: source)
        self.clientApp = "api"
        self.requestStartTime = Date()
        self.authenticatedRole = .none
        self.traceCollector = nil
    }
}
