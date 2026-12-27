import Foundation
import MLXCore

public actor ProcessWatchdog {
    private var timerTask: Task<Void, Never>?
    private let checkIntervalSeconds: TimeInterval
    private var onHeartbeatFailure: (@Sendable (String) -> Void)?
    private weak var client: UnixSocketClient?
    private weak var subprocessManager: SubprocessManager?

    public init(checkIntervalSeconds: TimeInterval = 5.0) {
        self.checkIntervalSeconds = checkIntervalSeconds
    }

    public func setFailureHandler(_ handler: @Sendable @escaping (String) -> Void) {
        self.onHeartbeatFailure = handler
    }

    public func startMonitoring(client: UnixSocketClient, subprocessManager: SubprocessManager) {
        stopMonitoring()
        self.client = client
        self.subprocessManager = subprocessManager

        timerTask = Task { [weak self, checkIntervalSeconds] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(checkIntervalSeconds * 1_000_000_000))
                guard !Task.isCancelled else { break }

                guard let self = self else { break }
                let isAlive = await self.checkHealth()
                if !isAlive {
                    await self.triggerFailure(reason: "Process watchdog detected unreachable or terminated Python process")
                    break
                }
            }
        }
    }

    public func stopMonitoring() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func checkHealth() async -> Bool {
        guard let sub = subprocessManager, await sub.isRunning else {
            return false
        }
        guard let cli = client, await cli.isConnected else {
            return false
        }

        do {
            try await cli.sendRequest(.ping())
            // Read response with short timeout
            let response = try await withThrowingTaskGroup(of: IPCResponse?.self) { group in
                group.addTask {
                    try await cli.readResponse()
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 3_000_000_000) // 3s timeout
                    return nil
                }
                if let first = try await group.next() {
                    group.cancelAll()
                    return first
                }
                return nil
            }
            return response?.event == "pong"
        } catch {
            return false
        }
    }

    private func triggerFailure(reason: String) {
        stopMonitoring()
        onHeartbeatFailure?(reason)
    }
}

