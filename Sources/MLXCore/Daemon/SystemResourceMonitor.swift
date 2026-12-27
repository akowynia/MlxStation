import Foundation
import Darwin
import MachO

public struct SystemMetrics: Sendable, Equatable {
    public let totalMemoryBytes: UInt64
    public let usedMemoryBytes: UInt64
    public let appAllocatedMemoryBytes: UInt64
    public let isUnderMemoryPressure: Bool

    public init(
        totalMemoryBytes: UInt64,
        usedMemoryBytes: UInt64,
        appAllocatedMemoryBytes: UInt64,
        isUnderMemoryPressure: Bool
    ) {
        self.totalMemoryBytes = totalMemoryBytes
        self.usedMemoryBytes = usedMemoryBytes
        self.appAllocatedMemoryBytes = appAllocatedMemoryBytes
        self.isUnderMemoryPressure = isUnderMemoryPressure
    }
}

public final class SystemResourceMonitor: @unchecked Sendable {
    public init() {}

    public func currentMetrics() -> SystemMetrics {
        let totalMemory = ProcessInfo.processInfo.physicalMemory

        var pageSize: vm_size_t = 0
        let hostPort = mach_host_self()
        host_page_size(hostPort, &pageSize)
        let effectivePageSize = UInt64(pageSize > 0 ? pageSize : 16384)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let kerr = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }

        let usedMemory: UInt64
        if kerr == KERN_SUCCESS {
            let active = UInt64(vmStats.active_count) * effectivePageSize
            let wired = UInt64(vmStats.wire_count) * effectivePageSize
            let compressed = UInt64(vmStats.compressor_page_count) * effectivePageSize
            usedMemory = active + wired + compressed
        } else {
            usedMemory = 0
        }

        var taskInfo = mach_task_basic_info()
        var taskCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let taskErr = withUnsafeMutablePointer(to: &taskInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(taskCount)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &taskCount)
            }
        }

        let appAllocated = (taskErr == KERN_SUCCESS) ? UInt64(taskInfo.resident_size) : 0
        let isPressure = totalMemory > 0 && Double(usedMemory) / Double(totalMemory) > 0.85

        return SystemMetrics(
            totalMemoryBytes: totalMemory,
            usedMemoryBytes: usedMemory,
            appAllocatedMemoryBytes: appAllocated,
            isUnderMemoryPressure: isPressure
        )
    }

    public func metricsStream(interval: TimeInterval = 1.0) -> AsyncStream<SystemMetrics> {
        AsyncStream { continuation in
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now(), repeating: interval)

            timer.setEventHandler { [weak self] in
                guard let self = self else {
                    continuation.finish()
                    return
                }
                let metrics = self.currentMetrics()
                continuation.yield(metrics)
            }

            continuation.onTermination = { @Sendable _ in
                timer.cancel()
            }

            timer.resume()
        }
    }
}

