import Foundation
import Observation

@Observable
public final class ServerState: @unchecked Sendable {
    public var isRunning: Bool
    public var isRestarting: Bool
    public var host: String
    public var port: Int
    public var isExposedToNetwork: Bool {
        didSet {
            host = isExposedToNetwork ? "0.0.0.0" : "127.0.0.1"
        }
    }
    public var lastErrorMessage: String?
    public var startedAt: Date?

    public var endpointDisplay: String {
        "\(host):\(port)"
    }

    public init(
        isRunning: Bool = false,
        host: String = "127.0.0.1",
        port: Int = 11434,
        isExposedToNetwork: Bool = false
    ) {
        self.isRunning = isRunning
        self.isRestarting = false
        self.host = isExposedToNetwork ? "0.0.0.0" : host
        self.port = port
        self.isExposedToNetwork = isExposedToNetwork
        self.lastErrorMessage = nil
        self.startedAt = isRunning ? Date() : nil
    }

    public func markStarted(host: String, port: Int) {
        self.isRunning = true
        self.isRestarting = false
        self.host = host
        self.port = port
        self.lastErrorMessage = nil
        self.startedAt = Date()
    }

    public func markStopped() {
        self.isRunning = false
        self.startedAt = nil
    }

    public func markFailed(error: String) {
        self.isRunning = false
        self.isRestarting = false
        self.lastErrorMessage = error
    }
}
