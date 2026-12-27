import Foundation
import Dispatch

public enum MemoryPressureLevel: Sendable, Equatable {
    case normal
    case warning
    case critical
}

public actor MemoryPressureMonitor {
    public typealias PressureHandler = @Sendable () async -> Void

    private var source: (any DispatchSourceMemoryPressure)?
    private let queue: DispatchQueue
    private var isMonitoring: Bool = false
    private var warningHandlers: [PressureHandler] = []
    private var criticalHandlers: [PressureHandler] = []
    public private(set) var currentLevel: MemoryPressureLevel = .normal

    public init(
        queue: DispatchQueue = DispatchQueue(label: "com.mlxstation.memory.pressure", qos: .userInteractive)
    ) {
        self.queue = queue
    }

    public func addWarningHandler(_ handler: @escaping PressureHandler) {
        warningHandlers.append(handler)
    }

    public func addCriticalHandler(_ handler: @escaping PressureHandler) {
        criticalHandlers.append(handler)
    }

    public func start() {
        guard !isMonitoring else { return }

        let pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: queue
        )

        pressureSource.setEventHandler { [weak self] in
            guard let self = self else { return }
            let data = pressureSource.data
            Task {
                if data.contains(.critical) {
                    await self.handlePressureLevel(.critical)
                } else if data.contains(.warning) {
                    await self.handlePressureLevel(.warning)
                }
            }
        }

        pressureSource.resume()
        self.source = pressureSource
        self.isMonitoring = true
    }

    public func stop() {
        guard isMonitoring else { return }
        source?.setEventHandler(handler: nil)
        source?.cancel()
        source = nil
        isMonitoring = false
    }

    public func simulatePressure(level: MemoryPressureLevel) async {
        await handlePressureLevel(level)
    }

    private func handlePressureLevel(_ level: MemoryPressureLevel) async {
        self.currentLevel = level
        switch level {
        case .warning:
            for handler in warningHandlers {
                await handler()
            }
        case .critical:
            for handler in criticalHandlers {
                await handler()
            }
        case .normal:
            break
        }
    }

    deinit {
        source?.setEventHandler(handler: nil)
        source?.cancel()
    }
}

