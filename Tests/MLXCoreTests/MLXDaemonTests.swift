import Foundation
import Testing
@testable import MLXCore

@Suite("MLXDaemon Tests")
struct MLXDaemonTests {
    @Test func daemonInitializationAndShutdown() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_daemon_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let daemon = try await MLXDaemon(
            baseDirectoryURL: tempDir,
            inMemoryDatabase: true,
            keepAliveDuration: 10
        )

        let metrics = daemon.resourceMonitor.currentMetrics()
        #expect(metrics.totalMemoryBytes > 0)

        await daemon.shutdown()
    }

    @Test func resourceMonitorMetrics() async throws {
        let monitor = SystemResourceMonitor()
        let metrics = monitor.currentMetrics()

        #expect(metrics.totalMemoryBytes > 0)
        #expect(metrics.usedMemoryBytes > 0)
        #expect(metrics.usedMemoryBytes <= metrics.totalMemoryBytes)
    }
}
