import Testing
import Foundation
@testable import MLXStationApp
import MLXCore

@Suite("FluidTop AppEnvironment Telemetry Tests")
struct FluidTopTelemetryTests {

    @Test("AppEnvironment samples hardware telemetry and bounds history to 60 entries")
    func testHardwareTelemetryHistoryBounding() async throws {
        let env = try await AppEnvironment.createDefault(inMemory: true)
        await env.refreshHardwareTelemetry()

        let initial = await MainActor.run { env.hardwareTelemetry }
        #expect(initial != nil)
        #expect((initial?.totalCores ?? 0) >= 1)

        if let sample = initial {
            await MainActor.run {
                for _ in 0..<75 {
                    env.recordHardwareTelemetrySnapshot(sample)
                }
                #expect(env.hardwareTelemetryHistory.count == 60)

                env.setTelemetryRefreshInterval(0.1)
                #expect(env.telemetryRefreshIntervalSeconds == 0.5)
                env.setTelemetryRefreshInterval(10.0)
                #expect(env.telemetryRefreshIntervalSeconds == 5.0)
            }
        }

        await env.shutdown()
    }
}
