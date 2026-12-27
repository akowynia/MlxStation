import Foundation
import IOKit.ps
import Darwin

public enum ThermalLevel: String, Codable, Sendable, Equatable {
    case nominal
    case fair
    case serious
    case critical

    public init(processState: ProcessInfo.ThermalState) {
        switch processState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}

public enum PowerSourceKind: String, Codable, Sendable, Equatable {
    case acPower = "ac_power"
    case battery = "battery"
    case unknown = "unknown"
}

public struct ThermalPowerPolicy: Codable, Sendable, Equatable {
    public var pauseOnThermalThrottling: Bool
    public var pauseOnLowBattery: Bool
    public var lowBatteryThresholdPercent: Int

    public init(
        pauseOnThermalThrottling: Bool = true,
        pauseOnLowBattery: Bool = true,
        lowBatteryThresholdPercent: Int = 25
    ) {
        self.pauseOnThermalThrottling = pauseOnThermalThrottling
        self.pauseOnLowBattery = pauseOnLowBattery
        self.lowBatteryThresholdPercent = max(5, min(90, lowBatteryThresholdPercent))
    }
}

public struct ThermalPowerSnapshot: Codable, Sendable, Equatable {
    public let thermalLevel: ThermalLevel
    public let powerSource: PowerSourceKind
    public let batteryPercent: Int?
    public let socPowerWatts: Double?
    public let shouldPauseBackgroundJobs: Bool
    public let pauseReason: String?
    public let timestamp: Date

    public init(
        thermalLevel: ThermalLevel,
        powerSource: PowerSourceKind,
        batteryPercent: Int?,
        socPowerWatts: Double?,
        shouldPauseBackgroundJobs: Bool,
        pauseReason: String?,
        timestamp: Date = Date()
    ) {
        self.thermalLevel = thermalLevel
        self.powerSource = powerSource
        self.batteryPercent = batteryPercent
        self.socPowerWatts = socPowerWatts
        self.shouldPauseBackgroundJobs = shouldPauseBackgroundJobs
        self.pauseReason = pauseReason
        self.timestamp = timestamp
    }
}

public actor ThermalPowerMonitor {
    private var policy: ThermalPowerPolicy
    private var observer: NSObjectProtocol?
    private var stateChangeHandlers: [@Sendable (ThermalPowerSnapshot) async -> Void] = []
    private let powerSampler = RootlessIOReportSampler()

    public init(policy: ThermalPowerPolicy = ThermalPowerPolicy()) {
        self.policy = policy
    }

    public static func evaluate(
        thermalLevel: ThermalLevel,
        powerSource: PowerSourceKind,
        batteryPercent: Int?,
        policy: ThermalPowerPolicy
    ) -> (shouldPause: Bool, reason: String?) {
        if policy.pauseOnThermalThrottling && (thermalLevel == .serious || thermalLevel == .critical) {
            return (true, "Thermal state is \(thermalLevel.rawValue)")
        }
        if policy.pauseOnLowBattery && powerSource == .battery, let pct = batteryPercent, pct <= policy.lowBatteryThresholdPercent {
            return (true, "Battery level \(pct)% is at or below threshold \(policy.lowBatteryThresholdPercent)%")
        }
        return (false, nil)
    }

    public static func readPowerSource() -> (source: PowerSourceKind, batteryPercent: Int?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return (.acPower, nil)
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let stateStr = (desc[kIOPSPowerSourceStateKey] as? String) ?? ""
            let currentCap = desc[kIOPSCurrentCapacityKey] as? Int
            let maxCap = desc[kIOPSMaxCapacityKey] as? Int
            let percent: Int?
            if let cur = currentCap, let max = maxCap, max > 0 {
                percent = Int((Double(cur) / Double(max)) * 100.0)
            } else {
                percent = nil
            }

            if stateStr == kIOPSBatteryPowerValue {
                return (.battery, percent)
            } else if stateStr == kIOPSACPowerValue {
                return (.acPower, percent)
            }
        }

        return (.unknown, nil)
    }

    public func currentPolicy() -> ThermalPowerPolicy {
        policy
    }

    public func setPolicy(_ newPolicy: ThermalPowerPolicy) {
        self.policy = newPolicy
    }

    public func addStateChangeHandler(_ handler: @escaping @Sendable (ThermalPowerSnapshot) async -> Void) {
        stateChangeHandlers.append(handler)
    }

    public func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            Task {
                await self.notifyHandlers()
            }
        }
    }

    public func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    public func currentSnapshot(socPowerWatts: Double? = nil) -> ThermalPowerSnapshot {
        let thermal = ThermalLevel(processState: ProcessInfo.processInfo.thermalState)
        let (source, batteryPct) = Self.readPowerSource()
        let eval = Self.evaluate(
            thermalLevel: thermal,
            powerSource: source,
            batteryPercent: batteryPct,
            policy: policy
        )
        return ThermalPowerSnapshot(
            thermalLevel: thermal,
            powerSource: source,
            batteryPercent: batteryPct,
            socPowerWatts: socPowerWatts,
            shouldPauseBackgroundJobs: eval.shouldPause,
            pauseReason: eval.reason
        )
    }

    public func shouldPauseBackgroundWork() -> (pause: Bool, reason: String?) {
        let snap = currentSnapshot()
        return (snap.shouldPauseBackgroundJobs, snap.pauseReason)
    }

    /// Samples average SoC power in Watts across a short measurement window without root privileges.
    /// Returns `nil` safely if IOReport channels are unavailable in the current sandbox/environment.
    public func sampleAveragePowerWatts(durationSeconds: TimeInterval = 0.25) async -> Double? {
        guard let baseline = powerSampler.captureBaseline() else {
            return nil
        }
        let clamped = max(0.05, min(2.0, durationSeconds))
        try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
        return powerSampler.computeAverageWatts(since: baseline)
    }

    private func notifyHandlers() async {
        let snapshot = currentSnapshot()
        for handler in stateChangeHandlers {
            await handler(snapshot)
        }
    }
}
