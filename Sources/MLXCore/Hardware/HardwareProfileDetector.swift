import Foundation
import Darwin

public struct HardwareProfile: Sendable, Codable, Equatable {
    public let chipName: String
    public let totalMemoryBytes: UInt64
    public let availableMemoryBytes: UInt64
    public let performanceCores: Int
    public let efficiencyCores: Int
    public let totalCores: Int
    public let estimatedMemoryBandwidthGBs: Double
    public let isAppleSilicon: Bool

    public var totalMemoryGB: Double {
        Double(totalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
    }

    public var usableVRAMBytes: UInt64 {
        UInt64(Double(totalMemoryBytes) * 0.75)
    }

    public var summary: String {
        let gb = Int((Double(totalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)).rounded())
        return "\(chipName) • \(gb) GB RAM • ~\(Int(estimatedMemoryBandwidthGBs)) GB/s • \(totalCores)C"
    }

    public init(
        chipName: String,
        totalMemoryBytes: UInt64,
        availableMemoryBytes: UInt64,
        performanceCores: Int,
        efficiencyCores: Int,
        totalCores: Int,
        estimatedMemoryBandwidthGBs: Double,
        isAppleSilicon: Bool
    ) {
        self.chipName = chipName
        self.totalMemoryBytes = totalMemoryBytes
        self.availableMemoryBytes = availableMemoryBytes
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.totalCores = totalCores
        self.estimatedMemoryBandwidthGBs = estimatedMemoryBandwidthGBs
        self.isAppleSilicon = isAppleSilicon
    }
}

public enum HardwareProfileDetector {
    public static func detect() -> HardwareProfile {
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let totalMem = ProcessInfo.processInfo.physicalMemory
        let totalCores = max(1, sysctlInt("hw.ncpu") ?? ProcessInfo.processInfo.processorCount)
        let pCores = sysctlInt("hw.perflevel0.physicalcpu") ?? max(1, totalCores / 2)
        let eCores = sysctlInt("hw.perflevel1.physicalcpu") ?? max(0, totalCores - pCores)
        let isARM = brand.lowercased().contains("apple") || sysctlInt("hw.optional.arm64") == 1
        let bandwidth = estimateMemoryBandwidthGBs(chipName: brand, totalMemoryBytes: totalMem)
        let availableMem = queryAvailableMemoryBytes(totalMemory: totalMem)

        return HardwareProfile(
            chipName: brand,
            totalMemoryBytes: totalMem,
            availableMemoryBytes: availableMem,
            performanceCores: pCores,
            efficiencyCores: eCores,
            totalCores: totalCores,
            estimatedMemoryBandwidthGBs: bandwidth,
            isAppleSilicon: isARM
        )
    }

    public static func estimateMemoryBandwidthGBs(chipName: String, totalMemoryBytes: UInt64) -> Double {
        let lower = chipName.lowercased()
        let memGB = Double(totalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)

        if lower.contains("m5") {
            if lower.contains("ultra") { return 1000.0 }
            if lower.contains("max") { return 600.0 }
            if lower.contains("pro") { return 300.0 }
            return 153.0
        }
        if lower.contains("m4") {
            if lower.contains("ultra") { return 819.0 }
            if lower.contains("max") { return memGB >= 64 ? 546.0 : 410.0 }
            if lower.contains("pro") { return 273.0 }
            return 120.0
        }
        if lower.contains("m3") {
            if lower.contains("ultra") { return 800.0 }
            if lower.contains("max") { return memGB >= 48 ? 400.0 : 300.0 }
            if lower.contains("pro") { return 150.0 }
            return 100.0
        }
        if lower.contains("m2") {
            if lower.contains("ultra") { return 800.0 }
            if lower.contains("max") { return 400.0 }
            if lower.contains("pro") { return 200.0 }
            return 100.0
        }
        if lower.contains("m1") {
            if lower.contains("ultra") { return 800.0 }
            if lower.contains("max") { return 400.0 }
            if lower.contains("pro") { return 200.0 }
            return 68.25
        }
        return 100.0
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        if sysctlbyname(name, &value, &size, nil, 0) == 0 {
            return Int(value)
        }
        var int32Value: Int32 = 0
        var size32 = MemoryLayout<Int32>.size
        if sysctlbyname(name, &int32Value, &size32, nil, 0) == 0 {
            return Int(int32Value)
        }
        return nil
    }

    private static func queryAvailableMemoryBytes(totalMemory: UInt64) -> UInt64 {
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
        if kerr == KERN_SUCCESS {
            let freeAndInactive = UInt64(vmStats.free_count + vmStats.inactive_count) * effectivePageSize
            return min(totalMemory, freeAndInactive)
        }
        return totalMemory / 2
    }
}
