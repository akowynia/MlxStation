import Foundation
import Dispatch

public enum ModelLifecycleState: Sendable, Equatable {
    case unloaded
    case loading(progress: Double)
    case ready(modelId: String, loadedAt: Date)
    case generating
    case coolingDown
}

public actor ModelLifecycleManager {
    public typealias UnloadHandler = @Sendable (String) async -> Void
    public typealias StateChangeHandler = @Sendable (ModelLifecycleState, String?) async -> Void

    private(set) public var state: ModelLifecycleState = .unloaded
    private(set) public var currentModelId: String?
    public private(set) var keepAliveDuration: TimeInterval

    private var idleTimer: (any DispatchSourceTimer)?
    private let timerQueue = DispatchQueue(label: "com.mlxstation.lifecycle.timer", qos: .utility)
    private var onUnloadRequired: UnloadHandler?
    private var onStateChanged: StateChangeHandler?

    public init(
        keepAliveDuration: TimeInterval = 300,
        onUnloadRequired: UnloadHandler? = nil,
        onStateChanged: StateChangeHandler? = nil
    ) {
        self.keepAliveDuration = keepAliveDuration
        self.onUnloadRequired = onUnloadRequired
        self.onStateChanged = onStateChanged
    }

    public func setOnUnloadRequired(_ handler: @escaping UnloadHandler) {
        self.onUnloadRequired = handler
    }

    public func setOnStateChanged(_ handler: @escaping StateChangeHandler) {
        self.onStateChanged = handler
    }

    private func notifyStateChanged() {
        let handler = onStateChanged
        let currentState = state
        let modelId = currentModelId
        guard let handler else { return }
        Task {
            await handler(currentState, modelId)
        }
    }

    public func setKeepAliveDuration(_ duration: TimeInterval) {
        self.keepAliveDuration = duration
        if case .ready = state {
            scheduleIdleTimer()
        }
    }

    public func beginLoading(modelId: String) {
        cancelIdleTimer()
        self.currentModelId = modelId
        self.state = .loading(progress: 0.0)
        notifyStateChanged()
    }

    public func updateLoadingProgress(_ progress: Double) {
        guard case .loading = state else { return }
        self.state = .loading(progress: progress)
        notifyStateChanged()
    }

    public func finishLoading(modelId: String) {
        self.currentModelId = modelId
        self.state = .ready(modelId: modelId, loadedAt: Date())
        scheduleIdleTimer()
        notifyStateChanged()
    }

    public func beginInference() throws {
        guard case .ready = state else {
            throw MLXStationError.invalidState("Cannot begin inference in state: \(state)")
        }
        cancelIdleTimer()
        self.state = .generating
        notifyStateChanged()
    }

    public func finishInference() {
        guard let modelId = currentModelId else {
            self.state = .unloaded
            notifyStateChanged()
            return
        }
        self.state = .ready(modelId: modelId, loadedAt: Date())
        scheduleIdleTimer()
        notifyStateChanged()
    }

    public func touch() {
        if case .ready = state {
            scheduleIdleTimer()
        }
    }

    public func touchActive() {
        touch()
    }

    public func evictCurrentModel() async throws {
        cancelIdleTimer()
        guard let modelId = currentModelId else {
            self.state = .unloaded
            notifyStateChanged()
            return
        }
        self.state = .coolingDown
        notifyStateChanged()
        if let handler = onUnloadRequired {
            await handler(modelId)
        }
        self.currentModelId = nil
        self.state = .unloaded
        notifyStateChanged()
    }

    public func unloadModel() async throws {
        try await evictCurrentModel()
    }

    private func handleIdleTimeout() async {
        guard case .ready = state, let modelId = currentModelId else {
            return
        }
        self.state = .coolingDown
        notifyStateChanged()
        if let handler = onUnloadRequired {
            await handler(modelId)
        }
        self.currentModelId = nil
        self.state = .unloaded
        cancelIdleTimer()
        notifyStateChanged()
    }

    private func scheduleIdleTimer() {
        cancelIdleTimer()
        guard keepAliveDuration > 0 else { return }

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + keepAliveDuration)
        timer.setEventHandler { [weak self] in
            Task { [weak self] in
                await self?.handleIdleTimeout()
            }
        }
        timer.resume()
        self.idleTimer = timer
    }

    private func cancelIdleTimer() {
        idleTimer?.setEventHandler(handler: nil)
        idleTimer?.cancel()
        idleTimer = nil
    }

    deinit {
        idleTimer?.setEventHandler(handler: nil)
        idleTimer?.cancel()
    }
}

