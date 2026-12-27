import Testing
import Foundation
import ArgumentParser
import MLXCore
@testable import mlxctl

@Suite("TopCommand & FluidTopRenderer Tests")
struct TopCommandTests {

    @Test("TopCommand parses fluidtop flags and rejects invalid ranges")
    func testTopCommandParsingAndValidation() throws {
        let cmd = try MLXControlCommand.parseAsRoot([
            "top",
            "--interval", "0.5",
            "--avg", "15",
            "--show-cores",
            "--once",
            "--json",
            "--port", "18080"
        ])
        let top = try #require(cmd as? TopCommand)
        #expect(top.interval == 0.5)
        #expect(top.avg == 15.0)
        #expect(top.showCores == true)
        #expect(top.once == true)
        #expect(top.json == true)
        #expect(top.port == 18080)

        #expect(throws: (any Error).self) {
            _ = try TopCommand.parse(["--interval", "0.05"])
        }
        #expect(throws: (any Error).self) {
            _ = try TopCommand.parse(["--avg", "999"])
        }
        #expect(throws: (any Error).self) {
            _ = try TopCommand.parse(["--powermetrics", "--remote"])
        }

        var invalidCmd = TopCommand()
        invalidCmd.interval = 0.05
        #expect(throws: ValidationError.self) {
            try invalidCmd.validate()
        }
    }

    @Test("FluidTopRenderer renders clusters, GPU, ANE, RAM, Swap, and handles narrow width without ANSI")
    func testFluidTopRenderer() {
        let snapshot = AppleSiliconTelemetrySnapshot(
            chipName: "Apple M4",
            totalCores: 10,
            estimatedMemoryBandwidthGBs: 120.0,
            cpu: CPUTelemetry(
                overallPercent: 42.5,
                eClusterPercent: 25.0,
                pClusterPercent: 60.0,
                eClusterFreqMHz: 1100.0,
                pClusterFreqMHz: 3100.0,
                perCorePercent: [20, 30, 50, 70],
                eCoreCount: 2,
                pCoreCount: 2
            ),
            gpu: GPUTelemetry(
                name: "Apple M4",
                utilizationPercent: 75.0,
                freqMHz: 1200.0,
                allocatedBytes: 2 * 1024 * 1024 * 1024,
                recommendedMaxBytes: 12 * 1024 * 1024 * 1024
            ),
            ane: ANETelemetry(utilizationPercent: 30.0, powerWatts: 2.4),
            power: PowerTelemetry(
                cpuWatts: 5.2,
                gpuWatts: 8.1,
                aneWatts: 2.4,
                dramWatts: 1.3,
                packageWatts: 17.0,
                averagePackageWatts: 14.5,
                averagingWindowSeconds: 30.0,
                source: .iorootless
            ),
            memory: MemoryTelemetry(
                totalBytes: 16 * 1024 * 1024 * 1024,
                usedBytes: 10 * 1024 * 1024 * 1024,
                activeBytes: 6 * 1024 * 1024 * 1024,
                wiredBytes: 2 * 1024 * 1024 * 1024,
                compressedBytes: 2 * 1024 * 1024 * 1024,
                freeBytes: 6 * 1024 * 1024 * 1024,
                appAllocatedBytes: 4 * 1024 * 1024 * 1024,
                swapTotalBytes: 2 * 1024 * 1024 * 1024,
                swapUsedBytes: 512 * 1024 * 1024,
                isUnderPressure: false
            ),
            thermalLevel: .nominal,
            powerSource: .acPower,
            batteryPercent: 100
        )

        let rendered = FluidTopRenderer.render(
            snapshot: snapshot,
            history: [snapshot],
            inference: FluidTopInferenceStatus(
                isDaemonOnline: true,
                activeModel: "mlx-community/Qwen2.5-7B-4bit",
                engine: "native_swift",
                status: "ready",
                vramBytes: 4_000_000_000,
                activeRequests: 0
            ),
            showCores: true,
            paused: false,
            width: 24,
            useColor: false,
            interactiveHints: true
        )

        #expect(rendered.contains("FLUIDTOP"))
        #expect(rendered.contains("E-Cluster"))
        #expect(rendered.contains("P-Cluster"))
        #expect(rendered.contains("GPU"))
        #expect(rendered.contains("ANE"))
        #expect(rendered.contains("Swap"))
        #expect(rendered.contains("17.00W"))
        #expect(rendered.contains("E0"))
        #expect(rendered.contains("P2"))
        #expect(rendered.contains("mlx-community/Qwen2.5-7B-4bit"))
        #expect(!rendered.contains("\u{001B}["))
    }
}
