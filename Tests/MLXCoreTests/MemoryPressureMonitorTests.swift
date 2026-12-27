import Testing
import Foundation
import MLXCore

@Suite("Memory Pressure Monitor Tests")
struct MemoryPressureMonitorTests {

    @Test func testWarningPressureHandlerTriggers() async throws {
        let monitor = MemoryPressureMonitor()
        let wasWarningCalled = ActorBox<Bool>(false)

        await monitor.addWarningHandler {
            await wasWarningCalled.setValue(true)
        }

        await monitor.simulatePressure(level: .warning)

        let result = await wasWarningCalled.value
        #expect(result == true)
        let currentLevel = await monitor.currentLevel
        #expect(currentLevel == .warning)
    }

    @Test func testCriticalPressureHandlerTriggers() async throws {
        let monitor = MemoryPressureMonitor()
        let wasCriticalCalled = ActorBox<Bool>(false)

        await monitor.addCriticalHandler {
            await wasCriticalCalled.setValue(true)
        }

        await monitor.simulatePressure(level: .critical)

        let result = await wasCriticalCalled.value
        #expect(result == true)
        let currentLevel = await monitor.currentLevel
        #expect(currentLevel == .critical)
    }

    @Test func testDaemonShortensKeepAliveOnWarning() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true, keepAliveDuration: 300)
        await daemon.memoryPressureMonitor.simulatePressure(level: .warning)

        let updatedDuration = await daemon.lifecycleManager.keepAliveDuration
        #expect(updatedDuration <= 60.0)
    }
}

private actor ActorBox<T: Sendable> {
    private var _value: T

    init(_ value: T) {
        self._value = value
    }

    var value: T {
        _value
    }

    func setValue(_ value: T) {
        self._value = value
    }
}

