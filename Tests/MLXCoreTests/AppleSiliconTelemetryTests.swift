import Testing
import Foundation
@testable import MLXCore

@Suite("Apple Silicon Telemetry Tests")
struct AppleSiliconTelemetryTests {

    @Test("MachCPULoadCalculator computes cluster and per-core usage accurately")
    func testMachCPULoadComputation() {
        let prev = [
            MachCPUTickSample(user: 100, system: 50, idle: 850, nice: 0), // E0: +20 active / +100 total = 20%
            MachCPUTickSample(user: 200, system: 100, idle: 700, nice: 0), // E1: +40 active / +100 total = 40%
            MachCPUTickSample(user: 300, system: 100, idle: 600, nice: 0), // P0: +80 active / +100 total = 80%
            MachCPUTickSample(user: 400, system: 100, idle: 500, nice: 0)  // P1: +60 active / +100 total = 60%
        ]
        let cur = [
            MachCPUTickSample(user: 115, system: 55, idle: 930, nice: 0),
            MachCPUTickSample(user: 230, system: 110, idle: 760, nice: 0),
            MachCPUTickSample(user: 360, system: 120, idle: 620, nice: 0),
            MachCPUTickSample(user: 450, system: 110, idle: 540, nice: 0)
        ]

        let result = MachCPULoadCalculator.computeUsage(
            previous: prev,
            current: cur,
            eCoreCount: 2,
            pCoreCount: 2
        )

        #expect(abs(result.overall - 50.0) < 0.01)
        #expect(abs((result.eCluster ?? 0) - 30.0) < 0.01)
        #expect(abs((result.pCluster ?? 0) - 70.0) < 0.01)
        #expect(result.perCore.count == 4)
        #expect(abs(result.perCore[0] - 20.0) < 0.01)
        #expect(abs(result.perCore[2] - 80.0) < 0.01)
    }

    @Test("MachCPULoadCalculator guards against wraparound, zero delta, and mismatches")
    func testMachCPULoadEdgeCases() {
        let prev = [MachCPUTickSample(user: 500, system: 200, idle: 300, nice: 0)]
        let wrapAround = [MachCPUTickSample(user: 10, system: 5, idle: 20, nice: 0)]
        let wrapped = MachCPULoadCalculator.computeUsage(previous: prev, current: wrapAround, eCoreCount: 0, pCoreCount: 1)
        #expect(wrapped.overall == 0.0)
        #expect(wrapped.perCore == [0.0])

        let identical = MachCPULoadCalculator.computeUsage(previous: prev, current: prev, eCoreCount: 0, pCoreCount: 1)
        #expect(identical.overall == 0.0)

        let mismatched = MachCPULoadCalculator.computeUsage(previous: prev, current: [], eCoreCount: 0, pCoreCount: 1)
        #expect(mismatched.overall == 0.0)
        #expect(mismatched.perCore.isEmpty)
    }

    @Test("IOReportMetricsClassifier avoids double-counting CPU energy and computes residency")
    func testIOReportClassifiers() {
        let energySamples = [
            IOReportChannelEnergySample(name: "CPU Energy", joules: 4.0),
            IOReportChannelEnergySample(name: "ECPU", joules: 1.0),
            IOReportChannelEnergySample(name: "PCPU", joules: 3.0),
            IOReportChannelEnergySample(name: "GPU Energy", joules: 6.0),
            IOReportChannelEnergySample(name: "ANE", joules: 1.5),
            IOReportChannelEnergySample(name: "DRAM", joules: 2.0)
        ]

        let breakdown = IOReportMetricsClassifier.classifyEnergy(channels: energySamples, elapsedSeconds: 2.0)
        #expect(abs((breakdown.cpuWatts ?? 0) - 2.0) < 0.001)
        #expect(abs((breakdown.gpuWatts ?? 0) - 3.0) < 0.001)
        #expect(abs((breakdown.aneWatts ?? 0) - 0.75) < 0.001)
        #expect(abs((breakdown.dramWatts ?? 0) - 1.0) < 0.001)
        #expect(abs((breakdown.packageWatts ?? 0) - 6.75) < 0.001)

        let states = [
            IOReportStateReading(name: "IDLE", residency: 500),
            IOReportStateReading(name: "600", residency: 250),
            IOReportStateReading(name: "1200MHz", residency: 250)
        ]
        let res = IOReportMetricsClassifier.computeActiveResidencyAndFreqMHz(states: states)
        #expect(abs((res?.activePercent ?? 0) - 50.0) < 0.01)
        #expect(abs((res?.averageFreqMHz ?? 0) - 900.0) < 0.01)
    }

    @Test("PowermetricsSampleParser parses valid plist and rejects malformed or oversized payloads")
    func testPowermetricsPlistParser() throws {
        let dict: [String: Any] = [
            "elapsed_ns": 1_000_000_000.0,
            "thermal_pressure": "Moderate",
            "processor": [
                "cpu_power": 4200.0,
                "gpu_power": 8500.0,
                "ane_power": 1100.0,
                "dram_power": 1800.0,
                "combined_power": 15600.0,
                "clusters": [
                    ["name": "E-Cluster", "freq_hz": 1_200_000_000.0, "idle_ratio": 0.75],
                    ["name": "P-Cluster", "freq_hz": 3_200_000_000.0, "idle_ratio": 0.25]
                ]
            ],
            "gpu": [
                "freq_hz": 1_398_000_000.0,
                "idle_ratio": 0.40
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        let parsed = try #require(PowermetricsSampleParser.parsePlist(plistData))

        #expect(abs((parsed.cpuWatts ?? 0) - 4.2) < 0.01)
        #expect(abs((parsed.gpuWatts ?? 0) - 8.5) < 0.01)
        #expect(abs((parsed.aneWatts ?? 0) - 1.1) < 0.01)
        #expect(abs((parsed.dramWatts ?? 0) - 1.8) < 0.01)
        #expect(abs((parsed.packageWatts ?? 0) - 15.6) < 0.01)
        #expect(abs((parsed.eClusterPercent ?? 0) - 25.0) < 0.01)
        #expect(abs((parsed.pClusterPercent ?? 0) - 75.0) < 0.01)
        #expect(abs((parsed.eClusterFreqMHz ?? 0) - 1200.0) < 0.1)
        #expect(abs((parsed.pClusterFreqMHz ?? 0) - 3200.0) < 0.1)
        #expect(abs((parsed.gpuUtilizationPercent ?? 0) - 60.0) < 0.01)
        #expect(abs((parsed.gpuFreqMHz ?? 0) - 1398.0) < 0.1)
        #expect(parsed.thermalPressure == .fair)

        #expect(PowermetricsSampleParser.parsePlist(Data()) == nil)
        #expect(PowermetricsSampleParser.parsePlist(Data("not a plist".utf8)) == nil)
        let oversized = Data(repeating: 0x20, count: PowermetricsSampleParser.maxPlistBytes + 1)
        #expect(PowermetricsSampleParser.parsePlist(oversized) == nil)
    }

    @Test("RollingPowerWindow evicts expired samples and computes window average")
    func testRollingPowerWindow() {
        var window = RollingPowerWindow(maxEntries: 5)
        let t0 = Date(timeIntervalSince1970: 1000)
        _ = window.append(watts: 10.0, at: t0, windowSeconds: 10.0)
        _ = window.append(watts: 20.0, at: t0.addingTimeInterval(5.0), windowSeconds: 10.0)
        let avgAt12 = window.append(watts: 30.0, at: t0.addingTimeInterval(12.0), windowSeconds: 10.0)
        // t0 (1000) expired when t=1012 and window=10 -> remaining: 20.0 and 30.0 -> avg 25.0
        #expect(abs(avgAt12 - 25.0) < 0.001)
    }

    @Test("AppleSiliconTelemetryMonitor samples live metrics and bounds history")
    func testMonitorSamplingAndBoundedHistory() async {
        let monitor = AppleSiliconTelemetryMonitor(maxHistoryCount: 10)
        for _ in 0..<15 {
            let snap = await monitor.sampleNow(averagingWindowSeconds: 10.0)
            #expect(snap.memory.totalBytes > 0)
            #expect(snap.cpu.overallPercent >= 0.0 && snap.cpu.overallPercent <= 100.0)
        }
        let history = await monitor.recentHistory(limit: 50)
        #expect(history.count == 10)
    }
}
