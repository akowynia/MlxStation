import Testing
import Foundation
import MLXCore

@Suite("Thermal Monitor & LaunchAgent Tests")
struct ThermalAndLaunchAgentTests {

    @Test func testThermalPowerPolicyTransitions() {
        let defaultPolicy = ThermalPowerPolicy(
            pauseOnThermalThrottling: true,
            pauseOnLowBattery: true,
            lowBatteryThresholdPercent: 25
        )

        let nominalAC = ThermalPowerMonitor.evaluate(
            thermalLevel: .nominal,
            powerSource: .acPower,
            batteryPercent: 100,
            policy: defaultPolicy
        )
        #expect(nominalAC.shouldPause == false)
        #expect(nominalAC.reason == nil)

        let fairBattery = ThermalPowerMonitor.evaluate(
            thermalLevel: .fair,
            powerSource: .battery,
            batteryPercent: 80,
            policy: defaultPolicy
        )
        #expect(fairBattery.shouldPause == false)

        let seriousAC = ThermalPowerMonitor.evaluate(
            thermalLevel: .serious,
            powerSource: .acPower,
            batteryPercent: 100,
            policy: defaultPolicy
        )
        #expect(seriousAC.shouldPause == true)
        #expect(seriousAC.reason?.contains("serious") == true)

        let criticalBattery = ThermalPowerMonitor.evaluate(
            thermalLevel: .critical,
            powerSource: .battery,
            batteryPercent: 90,
            policy: defaultPolicy
        )
        #expect(criticalBattery.shouldPause == true)
        #expect(criticalBattery.reason?.contains("critical") == true)

        let lowBattery = ThermalPowerMonitor.evaluate(
            thermalLevel: .nominal,
            powerSource: .battery,
            batteryPercent: 15,
            policy: defaultPolicy
        )
        #expect(lowBattery.shouldPause == true)
        #expect(lowBattery.reason?.contains("15%") == true)

        let disabledBatteryPolicy = ThermalPowerPolicy(
            pauseOnThermalThrottling: true,
            pauseOnLowBattery: false,
            lowBatteryThresholdPercent: 25
        )
        let lowBatteryIgnored = ThermalPowerMonitor.evaluate(
            thermalLevel: .nominal,
            powerSource: .battery,
            batteryPercent: 15,
            policy: disabledBatteryPolicy
        )
        #expect(lowBatteryIgnored.shouldPause == false)
    }

    @Test func testLaunchAgentPlistGenerationAndValidation() throws {
        let config = LaunchAgentConfig(
            executablePath: "/usr/local/bin/MLXStation",
            port: 11434,
            exposeToNetwork: true,
            standardOutPath: "/tmp/mlxstation.out.log",
            standardErrorPath: "/tmp/mlxstation.err.log"
        )
        let data = try LaunchAgentManager.generatePlistData(config: config)
        let dict = try LaunchAgentManager.validatePlistData(data)
        #expect(dict["Label"] as? String == "com.mlxstation.daemon")
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect(dict["KeepAlive"] as? Bool == true)
        let args = try #require(dict["ProgramArguments"] as? [String])
        #expect(args.contains("--headless"))
        #expect(args.contains("--port"))
        #expect(args.contains("11434"))
        #expect(args.contains("--expose"))

        let evilTraversal = LaunchAgentConfig(executablePath: "/usr/bin/../evil", port: 11434)
        #expect(throws: MLXStationError.self) {
            _ = try LaunchAgentManager.generatePlistData(config: evilTraversal)
        }

        let evilNull = LaunchAgentConfig(executablePath: "/usr/bin/app\0bad", port: 11434)
        #expect(throws: MLXStationError.self) {
            _ = try LaunchAgentManager.generatePlistData(config: evilNull)
        }
    }
}
