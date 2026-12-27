import Foundation
import Darwin
import MachO
import Metal

public enum TelemetrySourceKind: String, Codable, Sendable, Equatable {
    case iorootless = "iorootless"
    case powermetrics = "powermetrics"
    case limited = "limited"
}

public struct CPUTelemetry: Codable, Sendable, Equatable {
    public let overallPercent: Double
    public let eClusterPercent: Double?
    public let pClusterPercent: Double?
    public let eClusterFreqMHz: Double?
    public let pClusterFreqMHz: Double?
    public let perCorePercent: [Double]
    public let eCoreCount: Int
    public let pCoreCount: Int

    public init(
        overallPercent: Double,
        eClusterPercent: Double? = nil,
        pClusterPercent: Double? = nil,
        eClusterFreqMHz: Double? = nil,
        pClusterFreqMHz: Double? = nil,
        perCorePercent: [Double] = [],
        eCoreCount: Int = 0,
        pCoreCount: Int = 0
    ) {
        self.overallPercent = overallPercent
        self.eClusterPercent = eClusterPercent
        self.pClusterPercent = pClusterPercent
        self.eClusterFreqMHz = eClusterFreqMHz
        self.pClusterFreqMHz = pClusterFreqMHz
        self.perCorePercent = perCorePercent
        self.eCoreCount = eCoreCount
        self.pCoreCount = pCoreCount
    }
}

public struct GPUTelemetry: Codable, Sendable, Equatable {
    public let name: String?
    public let utilizationPercent: Double?
    public let freqMHz: Double?
    public let allocatedBytes: UInt64
    public let recommendedMaxBytes: UInt64

    public init(
        name: String? = nil,
        utilizationPercent: Double? = nil,
        freqMHz: Double? = nil,
        allocatedBytes: UInt64 = 0,
        recommendedMaxBytes: UInt64 = 0
    ) {
        self.name = name
        self.utilizationPercent = utilizationPercent
        self.freqMHz = freqMHz
        self.allocatedBytes = allocatedBytes
        self.recommendedMaxBytes = recommendedMaxBytes
    }
}

public struct ANETelemetry: Codable, Sendable, Equatable {
    public let utilizationPercent: Double?
    public let powerWatts: Double?

    public init(utilizationPercent: Double? = nil, powerWatts: Double? = nil) {
        self.utilizationPercent = utilizationPercent
        self.powerWatts = powerWatts
    }
}

public struct PowerTelemetry: Codable, Sendable, Equatable {
    public let cpuWatts: Double?
    public let gpuWatts: Double?
    public let aneWatts: Double?
    public let dramWatts: Double?
    public let packageWatts: Double?
    public let averagePackageWatts: Double?
    public let averagingWindowSeconds: Double
    public let source: TelemetrySourceKind

    public init(
        cpuWatts: Double? = nil,
        gpuWatts: Double? = nil,
        aneWatts: Double? = nil,
        dramWatts: Double? = nil,
        packageWatts: Double? = nil,
        averagePackageWatts: Double? = nil,
        averagingWindowSeconds: Double = 30.0,
        source: TelemetrySourceKind = .limited
    ) {
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.aneWatts = aneWatts
        self.dramWatts = dramWatts
        self.packageWatts = packageWatts
        self.averagePackageWatts = averagePackageWatts
        self.averagingWindowSeconds = averagingWindowSeconds
        self.source = source
    }
}

public struct MemoryTelemetry: Codable, Sendable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let activeBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let freeBytes: UInt64
    public let appAllocatedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64
    public let isUnderPressure: Bool

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        activeBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        freeBytes: UInt64,
        appAllocatedBytes: UInt64,
        swapTotalBytes: UInt64,
        swapUsedBytes: UInt64,
        isUnderPressure: Bool
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.activeBytes = activeBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.freeBytes = freeBytes
        self.appAllocatedBytes = appAllocatedBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.isUnderPressure = isUnderPressure
    }
}

public struct AppleSiliconTelemetrySnapshot: Codable, Sendable, Equatable {
    public let chipName: String
    public let totalCores: Int
    public let estimatedMemoryBandwidthGBs: Double
    public let cpu: CPUTelemetry
    public let gpu: GPUTelemetry
    public let ane: ANETelemetry
    public let power: PowerTelemetry
    public let memory: MemoryTelemetry
    public let thermalLevel: ThermalLevel
    public let powerSource: PowerSourceKind
    public let batteryPercent: Int?
    public let timestamp: Date

    public init(
        chipName: String,
        totalCores: Int,
        estimatedMemoryBandwidthGBs: Double,
        cpu: CPUTelemetry,
        gpu: GPUTelemetry,
        ane: ANETelemetry,
        power: PowerTelemetry,
        memory: MemoryTelemetry,
        thermalLevel: ThermalLevel,
        powerSource: PowerSourceKind,
        batteryPercent: Int?,
        timestamp: Date = Date()
    ) {
        self.chipName = chipName
        self.totalCores = totalCores
        self.estimatedMemoryBandwidthGBs = estimatedMemoryBandwidthGBs
        self.cpu = cpu
        self.gpu = gpu
        self.ane = ane
        self.power = power
        self.memory = memory
        self.thermalLevel = thermalLevel
        self.powerSource = powerSource
        self.batteryPercent = batteryPercent
        self.timestamp = timestamp
    }
}

public struct MachCPUTickSample: Sendable, Equatable {
    public let user: UInt32
    public let system: UInt32
    public let idle: UInt32
    public let nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public enum MachCPULoadCalculator {
    public static func readProcessorTicks() -> [MachCPUTickSample]? {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard result == KERN_SUCCESS, let info = cpuInfo else {
            return nil
        }

        defer {
            let byteSize = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
        }

        let cpuCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)
        guard cpuCount > 0, Int(numCPUInfo) >= cpuCount * stride else {
            return nil
        }

        var samples: [MachCPUTickSample] = []
        samples.reserveCapacity(cpuCount)
        for index in 0..<cpuCount {
            let base = index * stride
            let user = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            let nice = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            samples.append(MachCPUTickSample(user: user, system: system, idle: idle, nice: nice))
        }
        return samples
    }

    public static func computeUsage(
        previous: [MachCPUTickSample],
        current: [MachCPUTickSample],
        eCoreCount: Int,
        pCoreCount: Int
    ) -> (overall: Double, eCluster: Double?, pCluster: Double?, perCore: [Double]) {
        guard !current.isEmpty, previous.count == current.count else {
            return (0.0, nil, nil, Array(repeating: 0.0, count: current.count))
        }

        var perCore: [Double] = []
        perCore.reserveCapacity(current.count)
        var totalActive: UInt64 = 0
        var totalTicks: UInt64 = 0

        for i in 0..<current.count {
            let prev = previous[i]
            let cur = current[i]
            let dUser = cur.user >= prev.user ? UInt64(cur.user - prev.user) : 0
            let dSys = cur.system >= prev.system ? UInt64(cur.system - prev.system) : 0
            let dNice = cur.nice >= prev.nice ? UInt64(cur.nice - prev.nice) : 0
            let dIdle = cur.idle >= prev.idle ? UInt64(cur.idle - prev.idle) : 0

            let active = dUser + dSys + dNice
            let all = active + dIdle
            totalActive += active
            totalTicks += all

            if all > 0 {
                let pct = min(100.0, max(0.0, (Double(active) / Double(all)) * 100.0))
                perCore.append(pct)
            } else {
                perCore.append(0.0)
            }
        }

        let overall = totalTicks > 0
            ? min(100.0, max(0.0, (Double(totalActive) / Double(totalTicks)) * 100.0))
            : 0.0

        var eCluster: Double? = nil
        var pCluster: Double? = nil
        if eCoreCount > 0, pCoreCount > 0, eCoreCount + pCoreCount <= perCore.count {
            let eSlice = perCore.prefix(eCoreCount)
            let pSlice = perCore.dropFirst(eCoreCount).prefix(pCoreCount)
            if !eSlice.isEmpty {
                eCluster = eSlice.reduce(0.0, +) / Double(eSlice.count)
            }
            if !pSlice.isEmpty {
                pCluster = pSlice.reduce(0.0, +) / Double(pSlice.count)
            }
        } else if pCoreCount > 0, eCoreCount == 0 {
            pCluster = overall
        }

        return (overall, eCluster, pCluster, perCore)
    }
}

public enum MemoryTelemetryReader {
    public static func read(appAllocatedOverride: UInt64? = nil) -> MemoryTelemetry {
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

        let activeBytes: UInt64
        let wiredBytes: UInt64
        let compressedBytes: UInt64
        let freeBytes: UInt64
        let usedBytes: UInt64

        if kerr == KERN_SUCCESS {
            activeBytes = UInt64(vmStats.active_count) * effectivePageSize
            wiredBytes = UInt64(vmStats.wire_count) * effectivePageSize
            compressedBytes = UInt64(vmStats.compressor_page_count) * effectivePageSize
            let freeAndInactive = UInt64(vmStats.free_count + vmStats.inactive_count) * effectivePageSize
            usedBytes = activeBytes + wiredBytes + compressedBytes
            freeBytes = min(totalMemory, max(freeAndInactive, totalMemory > usedBytes ? totalMemory - usedBytes : 0))
        } else {
            activeBytes = 0
            wiredBytes = 0
            compressedBytes = 0
            usedBytes = 0
            freeBytes = totalMemory
        }

        let appAllocated: UInt64
        if let override = appAllocatedOverride {
            appAllocated = override
        } else {
            var taskInfo = mach_task_basic_info()
            var taskCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
            let taskErr = withUnsafeMutablePointer(to: &taskInfo) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(taskCount)) {
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &taskCount)
                }
            }
            appAllocated = (taskErr == KERN_SUCCESS) ? UInt64(taskInfo.resident_size) : 0
        }

        let swap = readSwapUsage()
        let isPressure = totalMemory > 0 && Double(usedBytes) / Double(totalMemory) > 0.85

        return MemoryTelemetry(
            totalBytes: totalMemory,
            usedBytes: usedBytes,
            activeBytes: activeBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            freeBytes: freeBytes,
            appAllocatedBytes: appAllocated,
            swapTotalBytes: swap.totalBytes,
            swapUsedBytes: swap.usedBytes,
            isUnderPressure: isPressure
        )
    }

    public static func readSwapUsage() -> (totalBytes: UInt64, usedBytes: UInt64) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (UInt64(max(0, swap.xsu_total)), UInt64(max(0, swap.xsu_used)))
    }
}

public enum MetalGPUInfoReader {
    public static func read() -> (name: String?, allocatedBytes: UInt64, recommendedMaxBytes: UInt64) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return (nil, 0, 0)
        }
        return (
            device.name,
            UInt64(max(0, device.currentAllocatedSize)),
            UInt64(max(0, device.recommendedMaxWorkingSetSize))
        )
    }
}

public struct EnergyPowerBreakdown: Sendable, Equatable {
    public let cpuWatts: Double?
    public let gpuWatts: Double?
    public let aneWatts: Double?
    public let dramWatts: Double?
    public let packageWatts: Double?

    public init(
        cpuWatts: Double? = nil,
        gpuWatts: Double? = nil,
        aneWatts: Double? = nil,
        dramWatts: Double? = nil,
        packageWatts: Double? = nil
    ) {
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.aneWatts = aneWatts
        self.dramWatts = dramWatts
        self.packageWatts = packageWatts
    }
}

public struct IOReportChannelEnergySample: Sendable, Equatable {
    public let name: String
    public let joules: Double

    public init(name: String, joules: Double) {
        self.name = name
        self.joules = joules
    }
}

public struct IOReportStateReading: Sendable, Equatable {
    public let name: String
    public let residency: Int64

    public init(name: String, residency: Int64) {
        self.name = name
        self.residency = residency
    }
}

public enum IOReportMetricsClassifier {
    public static func classifyEnergy(
        channels: [IOReportChannelEnergySample],
        elapsedSeconds: Double
    ) -> EnergyPowerBreakdown {
        guard elapsedSeconds > 0.05 else {
            return EnergyPowerBreakdown()
        }

        var aggregateCPUJoules: Double?
        var clusterCPUJoules = 0.0
        var hasClusterCPU = false
        var gpuJoules = 0.0
        var hasGPU = false
        var aneJoules = 0.0
        var hasANE = false
        var dramJoules = 0.0
        var hasDRAM = false
        var packageRailJoules: Double?

        for ch in channels where ch.joules > 0 {
            let lower = ch.name.lowercased()
            if lower == "cpu energy" || lower == "cpu" {
                aggregateCPUJoules = (aggregateCPUJoules ?? 0) + ch.joules
            } else if lower.contains("ecpu") || lower.contains("pcpu") || lower.contains("eacc") || lower.contains("pacc") || lower.contains("cpu") {
                if !lower.contains("package") && !lower.contains("dram") {
                    clusterCPUJoules += ch.joules
                    hasClusterCPU = true
                }
            } else if lower.contains("gpu") {
                gpuJoules += ch.joules
                hasGPU = true
            } else if lower.contains("ane") {
                aneJoules += ch.joules
                hasANE = true
            } else if lower.contains("dram") {
                dramJoules += ch.joules
                hasDRAM = true
            } else if lower.contains("package") || lower.contains("soc") {
                packageRailJoules = (packageRailJoules ?? 0) + ch.joules
            }
        }

        let resolvedCPUJoules: Double? = aggregateCPUJoules ?? (hasClusterCPU ? clusterCPUJoules : nil)

        func clampedWatts(_ joules: Double?) -> Double? {
            guard let j = joules else { return nil }
            let w = j / elapsedSeconds
            guard w >= 0.001 && w < 500.0 else { return nil }
            return w
        }

        let cpuW = clampedWatts(resolvedCPUJoules)
        let gpuW = clampedWatts(hasGPU ? gpuJoules : nil)
        let aneW = clampedWatts(hasANE ? aneJoules : nil)
        let dramW = clampedWatts(hasDRAM ? dramJoules : nil)

        let explicitPkgW = clampedWatts(packageRailJoules)
        let subsystemSum = [cpuW, gpuW, aneW, dramW].compactMap { $0 }.reduce(0.0, +)
        let pkgW: Double?
        if let explicitPkgW {
            pkgW = explicitPkgW
        } else if subsystemSum > 0.01 && subsystemSum < 500.0 {
            pkgW = subsystemSum
        } else {
            pkgW = nil
        }

        return EnergyPowerBreakdown(
            cpuWatts: cpuW,
            gpuWatts: gpuW,
            aneWatts: aneW,
            dramWatts: dramW,
            packageWatts: pkgW
        )
    }

    public static func computeActiveResidencyAndFreqMHz(
        states: [IOReportStateReading]
    ) -> (activePercent: Double, averageFreqMHz: Double?)? {
        guard !states.isEmpty else { return nil }
        var totalResidency: Double = 0
        var activeResidency: Double = 0
        var weightedFreqSum: Double = 0

        for state in states where state.residency > 0 {
            let r = Double(state.residency)
            totalResidency += r
            let upper = state.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let isIdle = upper == "IDLE" || upper == "OFF" || upper == "DOWN" || upper == "INACTIVE" || upper.hasPrefix("IDLE")
            if !isIdle {
                activeResidency += r
                if let mhz = parseFrequencyMHz(stateName: upper) {
                    weightedFreqSum += r * mhz
                }
            }
        }

        guard totalResidency > 0 else { return nil }
        let pct = min(100.0, max(0.0, (activeResidency / totalResidency) * 100.0))
        let avgFreq = activeResidency > 0 && weightedFreqSum > 0 ? (weightedFreqSum / activeResidency) : nil
        return (pct, avgFreq)
    }

    private static func parseFrequencyMHz(stateName: String) -> Double? {
        let digits = stateName.prefix(while: { $0.isNumber || $0 == "." })
        if !digits.isEmpty, let val = Double(digits), val >= 50.0, val <= 10000.0 {
            return val
        }
        return nil
    }
}

/// Dynamic rootless IOReport sampler for Energy Model, CPU Stats, and GPU Stats.
final class RootlessIOReportSampler: @unchecked Sendable {
    private typealias CopyChannelsInGroupFn = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias CreateSubscriptionFn = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
    private typealias CreateSamplesFn = @convention(c) (UnsafeMutableRawPointer, CFMutableDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDeltaFn = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias GetChannelNameFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias GetSubGroupFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias GetSimpleValueFn = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias GetUnitLabelFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StateGetCountFn = @convention(c) (CFDictionary) -> Int32
    private typealias StateGetNameForIndexFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StateGetResidencyFn = @convention(c) (CFDictionary, Int32) -> Int64

    struct GroupSubscription {
        let subscription: UnsafeMutableRawPointer
        let channels: CFMutableDictionary
    }

    struct Baseline {
        let energySample: CFDictionary?
        let cpuSample: CFDictionary?
        let gpuSample: CFDictionary?
        let time: TimeInterval
    }

    struct TelemetryDelta {
        let power: EnergyPowerBreakdown
        let eClusterFreqMHz: Double?
        let pClusterFreqMHz: Double?
        let gpuUtilizationPercent: Double?
        let gpuFreqMHz: Double?
    }

    private var handle: UnsafeMutableRawPointer?
    private var energyGroup: GroupSubscription?
    private var cpuGroup: GroupSubscription?
    private var gpuGroup: GroupSubscription?

    private var copyChannels: CopyChannelsInGroupFn?
    private var createSub: CreateSubscriptionFn?
    private var createSamples: CreateSamplesFn?
    private var createDelta: CreateSamplesDeltaFn?
    private var getChannelName: GetChannelNameFn?
    private var getSubGroup: GetSubGroupFn?
    private var getSimpleValue: GetSimpleValueFn?
    private var getUnitLabel: GetUnitLabelFn?
    private var stateGetCount: StateGetCountFn?
    private var stateGetNameForIndex: StateGetNameForIndexFn?
    private var stateGetResidency: StateGetResidencyFn?
    private let isEnergyAvailable: Bool

    init() {
        guard let lib = dlopen("libIOReport.dylib", RTLD_LAZY) else {
            self.isEnergyAvailable = false
            return
        }
        self.handle = lib

        guard let pCopy = dlsym(lib, "IOReportCopyChannelsInGroup"),
              let pSub = dlsym(lib, "IOReportCreateSubscription"),
              let pSamples = dlsym(lib, "IOReportCreateSamples"),
              let pDelta = dlsym(lib, "IOReportCreateSamplesDelta"),
              let pName = dlsym(lib, "IOReportChannelGetChannelName"),
              let pVal = dlsym(lib, "IOReportSimpleGetIntegerValue"),
              let pUnit = dlsym(lib, "IOReportChannelGetUnitLabel") else {
            self.isEnergyAvailable = false
            return
        }

        let copyFn = unsafeBitCast(pCopy, to: CopyChannelsInGroupFn.self)
        let subFn = unsafeBitCast(pSub, to: CreateSubscriptionFn.self)
        self.copyChannels = copyFn
        self.createSub = subFn
        self.createSamples = unsafeBitCast(pSamples, to: CreateSamplesFn.self)
        self.createDelta = unsafeBitCast(pDelta, to: CreateSamplesDeltaFn.self)
        self.getChannelName = unsafeBitCast(pName, to: GetChannelNameFn.self)
        self.getSimpleValue = unsafeBitCast(pVal, to: GetSimpleValueFn.self)
        self.getUnitLabel = unsafeBitCast(pUnit, to: GetUnitLabelFn.self)

        if let pSubGroup = dlsym(lib, "IOReportChannelGetSubGroup") {
            self.getSubGroup = unsafeBitCast(pSubGroup, to: GetSubGroupFn.self)
        }
        if let pCount = dlsym(lib, "IOReportStateGetCount"),
           let pStateName = dlsym(lib, "IOReportStateGetNameForIndex"),
           let pRes = dlsym(lib, "IOReportStateGetResidency") {
            self.stateGetCount = unsafeBitCast(pCount, to: StateGetCountFn.self)
            self.stateGetNameForIndex = unsafeBitCast(pStateName, to: StateGetNameForIndexFn.self)
            self.stateGetResidency = unsafeBitCast(pRes, to: StateGetResidencyFn.self)
        }

        self.energyGroup = Self.makeGroupSubscription(groupName: "Energy Model", copyFn: copyFn, subFn: subFn)
        self.cpuGroup = Self.makeGroupSubscription(groupName: "CPU Stats", copyFn: copyFn, subFn: subFn)
        self.gpuGroup = Self.makeGroupSubscription(groupName: "GPU Stats", copyFn: copyFn, subFn: subFn)
        self.isEnergyAvailable = self.energyGroup != nil
    }

    private static func makeGroupSubscription(
        groupName: String,
        copyFn: CopyChannelsInGroupFn,
        subFn: CreateSubscriptionFn
    ) -> GroupSubscription? {
        guard let rawChannels = copyFn(groupName as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, rawChannels) else {
            return nil
        }
        var outSubbed: Unmanaged<CFMutableDictionary>? = nil
        guard let sub = subFn(nil, mutable, &outSubbed, 0, nil) else {
            return nil
        }
        return GroupSubscription(
            subscription: sub,
            channels: outSubbed?.takeRetainedValue() ?? mutable
        )
    }

    deinit {
        if let lib = handle {
            dlclose(lib)
        }
    }

    var hasAnyChannels: Bool {
        isEnergyAvailable || cpuGroup != nil || gpuGroup != nil
    }

    func captureBaseline() -> (sample: CFDictionary, time: TimeInterval)? {
        guard let full = captureFullBaseline(), let energy = full.energySample else {
            return nil
        }
        return (energy, full.time)
    }

    func captureFullBaseline() -> Baseline? {
        guard hasAnyChannels, let createSamples else { return nil }
        let energy = energyGroup.flatMap { createSamples($0.subscription, $0.channels, nil)?.takeRetainedValue() }
        let cpu = cpuGroup.flatMap { createSamples($0.subscription, $0.channels, nil)?.takeRetainedValue() }
        let gpu = gpuGroup.flatMap { createSamples($0.subscription, $0.channels, nil)?.takeRetainedValue() }
        guard energy != nil || cpu != nil || gpu != nil else { return nil }
        return Baseline(energySample: energy, cpuSample: cpu, gpuSample: gpu, time: CFAbsoluteTimeGetCurrent())
    }

    func computeAverageWatts(since baseline: (sample: CFDictionary, time: TimeInterval)) -> Double? {
        let fullBase = Baseline(energySample: baseline.sample, cpuSample: nil, gpuSample: nil, time: baseline.time)
        return computeDelta(since: fullBase)?.power.packageWatts
    }

    func computeDelta(since baseline: Baseline) -> TelemetryDelta? {
        guard let createSamples, let createDelta else { return nil }
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - baseline.time
        guard elapsed > 0.05 else { return nil }

        var power = EnergyPowerBreakdown()
        if let eg = energyGroup,
           let baseEnergy = baseline.energySample,
           let nextEnergy = createSamples(eg.subscription, eg.channels, nil)?.takeRetainedValue(),
           let delta = createDelta(baseEnergy, nextEnergy, nil)?.takeRetainedValue() {
            power = parseEnergyDelta(delta, elapsed: elapsed)
        }

        var eFreq: Double?
        var pFreq: Double?
        if let cg = cpuGroup,
           let baseCPU = baseline.cpuSample,
           let nextCPU = createSamples(cg.subscription, cg.channels, nil)?.takeRetainedValue(),
           let delta = createDelta(baseCPU, nextCPU, nil)?.takeRetainedValue() {
            let parsed = parseCPUDelta(delta)
            eFreq = parsed.eFreqMHz
            pFreq = parsed.pFreqMHz
        }

        var gpuUtil: Double?
        var gpuFreq: Double?
        if let gg = gpuGroup,
           let baseGPU = baseline.gpuSample,
           let nextGPU = createSamples(gg.subscription, gg.channels, nil)?.takeRetainedValue(),
           let delta = createDelta(baseGPU, nextGPU, nil)?.takeRetainedValue() {
            let parsed = parseGPUDelta(delta)
            gpuUtil = parsed.utilPercent
            gpuFreq = parsed.freqMHz
        }

        return TelemetryDelta(
            power: power,
            eClusterFreqMHz: eFreq,
            pClusterFreqMHz: pFreq,
            gpuUtilizationPercent: gpuUtil,
            gpuFreqMHz: gpuFreq
        )
    }

    private func parseEnergyDelta(_ delta: CFDictionary, elapsed: TimeInterval) -> EnergyPowerBreakdown {
        guard let getChannelName,
              let getSimpleValue,
              let getUnitLabel,
              let dict = delta as? [String: Any],
              let items = dict["IOReportChannels"] as? [CFDictionary] else {
            return EnergyPowerBreakdown()
        }

        var samples: [IOReportChannelEnergySample] = []
        samples.reserveCapacity(items.count)
        for item in items {
            let name = (getChannelName(item)?.takeUnretainedValue() as String?) ?? ""
            let rawVal = Double(getSimpleValue(item, 0))
            guard rawVal > 0 else { continue }
            let unit = ((getUnitLabel(item)?.takeUnretainedValue() as String?) ?? "").lowercased()
            let joules: Double
            if unit.contains("nj") {
                joules = rawVal * 1e-9
            } else if unit.contains("uj") {
                joules = rawVal * 1e-6
            } else if unit.contains("mj") {
                joules = rawVal * 1e-3
            } else if unit == "j" {
                joules = rawVal
            } else {
                continue
            }
            samples.append(IOReportChannelEnergySample(name: name, joules: joules))
        }

        return IOReportMetricsClassifier.classifyEnergy(channels: samples, elapsedSeconds: elapsed)
    }

    private func readStates(from item: CFDictionary) -> [IOReportStateReading] {
        guard let stateGetCount,
              let stateGetNameForIndex,
              let stateGetResidency else {
            return []
        }
        let count = Int(stateGetCount(item))
        guard count > 0, count < 256 else { return [] }
        var readings: [IOReportStateReading] = []
        readings.reserveCapacity(count)
        for idx in 0..<count {
            let name = (stateGetNameForIndex(item, Int32(idx))?.takeUnretainedValue() as String?) ?? ""
            let residency = stateGetResidency(item, Int32(idx))
            readings.append(IOReportStateReading(name: name, residency: residency))
        }
        return readings
    }

    private func parseCPUDelta(_ delta: CFDictionary) -> (eFreqMHz: Double?, pFreqMHz: Double?) {
        guard let getChannelName,
              let dict = delta as? [String: Any],
              let items = dict["IOReportChannels"] as? [CFDictionary] else {
            return (nil, nil)
        }

        var eFreqs: [Double] = []
        var pFreqs: [Double] = []

        for item in items {
            let name = ((getChannelName(item)?.takeUnretainedValue() as String?) ?? "").uppercased()
            let subGroup = ((getSubGroup?(item)?.takeUnretainedValue() as String?) ?? "").uppercased()
            guard subGroup.contains("PERF") || name.contains("ECPU") || name.contains("PCPU") else {
                continue
            }
            let states = readStates(from: item)
            guard let parsed = IOReportMetricsClassifier.computeActiveResidencyAndFreqMHz(states: states),
                  let freq = parsed.averageFreqMHz else {
                continue
            }
            if name.hasPrefix("E") {
                eFreqs.append(freq)
            } else if name.hasPrefix("P") {
                pFreqs.append(freq)
            }
        }

        let avgE = eFreqs.isEmpty ? nil : eFreqs.reduce(0, +) / Double(eFreqs.count)
        let avgP = pFreqs.isEmpty ? nil : pFreqs.reduce(0, +) / Double(pFreqs.count)
        return (avgE, avgP)
    }

    private func parseGPUDelta(_ delta: CFDictionary) -> (utilPercent: Double?, freqMHz: Double?) {
        guard let getChannelName,
              let dict = delta as? [String: Any],
              let items = dict["IOReportChannels"] as? [CFDictionary] else {
            return (nil, nil)
        }

        for item in items {
            let name = ((getChannelName(item)?.takeUnretainedValue() as String?) ?? "").uppercased()
            let subGroup = ((getSubGroup?(item)?.takeUnretainedValue() as String?) ?? "").uppercased()
            guard name.contains("GPUPH") || subGroup.contains("GPU PERFORMANCE") else {
                continue
            }
            let states = readStates(from: item)
            if let parsed = IOReportMetricsClassifier.computeActiveResidencyAndFreqMHz(states: states) {
                return (parsed.activePercent, parsed.averageFreqMHz)
            }
        }
        return (nil, nil)
    }
}

public struct PowermetricsParsedSample: Sendable, Equatable {
    public let cpuWatts: Double?
    public let gpuWatts: Double?
    public let aneWatts: Double?
    public let dramWatts: Double?
    public let packageWatts: Double?
    public let eClusterPercent: Double?
    public let pClusterPercent: Double?
    public let eClusterFreqMHz: Double?
    public let pClusterFreqMHz: Double?
    public let gpuUtilizationPercent: Double?
    public let gpuFreqMHz: Double?
    public let thermalPressure: ThermalLevel?

    public init(
        cpuWatts: Double? = nil,
        gpuWatts: Double? = nil,
        aneWatts: Double? = nil,
        dramWatts: Double? = nil,
        packageWatts: Double? = nil,
        eClusterPercent: Double? = nil,
        pClusterPercent: Double? = nil,
        eClusterFreqMHz: Double? = nil,
        pClusterFreqMHz: Double? = nil,
        gpuUtilizationPercent: Double? = nil,
        gpuFreqMHz: Double? = nil,
        thermalPressure: ThermalLevel? = nil
    ) {
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.aneWatts = aneWatts
        self.dramWatts = dramWatts
        self.packageWatts = packageWatts
        self.eClusterPercent = eClusterPercent
        self.pClusterPercent = pClusterPercent
        self.eClusterFreqMHz = eClusterFreqMHz
        self.pClusterFreqMHz = pClusterFreqMHz
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.gpuFreqMHz = gpuFreqMHz
        self.thermalPressure = thermalPressure
    }
}

public enum PowermetricsSampleParser {
    public static let maxPlistBytes = 4 * 1024 * 1024

    public static func parsePlist(_ data: Data) -> PowermetricsParsedSample? {
        guard !data.isEmpty, data.count <= maxPlistBytes else {
            return nil
        }
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let elapsedNs = (root["elapsed_ns"] as? Double) ?? Double(root["elapsed_ns"] as? Int64 ?? 0)
        let elapsedSec = elapsedNs > 0 ? (elapsedNs / 1_000_000_000.0) : 1.0

        func mwToWatts(_ val: Any?) -> Double? {
            if let d = val as? Double, d >= 0, d < 500_000 { return d / 1000.0 }
            if let i = val as? Int, i >= 0, i < 500_000 { return Double(i) / 1000.0 }
            return nil
        }

        func energyToWatts(_ val: Any?) -> Double? {
            guard elapsedSec > 0 else { return nil }
            if let d = val as? Double, d >= 0 {
                let w = (d / 1000.0) / elapsedSec
                return w < 500.0 ? w : nil
            }
            if let i = val as? Int, i >= 0 {
                let w = (Double(i) / 1000.0) / elapsedSec
                return w < 500.0 ? w : nil
            }
            return nil
        }

        var cpuW: Double?
        var gpuW: Double?
        var aneW: Double?
        var dramW: Double?
        var pkgW: Double?
        var ePct: Double?
        var pPct: Double?
        var eFreq: Double?
        var pFreq: Double?

        if let proc = root["processor"] as? [String: Any] {
            cpuW = mwToWatts(proc["cpu_power"]) ?? energyToWatts(proc["cpu_energy"])
            gpuW = mwToWatts(proc["gpu_power"]) ?? energyToWatts(proc["gpu_energy"])
            aneW = mwToWatts(proc["ane_power"]) ?? energyToWatts(proc["ane_energy"])
            dramW = mwToWatts(proc["dram_power"]) ?? energyToWatts(proc["dram_energy"])
            pkgW = mwToWatts(proc["combined_power"]) ?? energyToWatts(proc["package_energy"])

            if let clusters = proc["clusters"] as? [[String: Any]] {
                for cluster in clusters {
                    let name = (cluster["name"] as? String ?? "").uppercased()
                    let freqHz = (cluster["freq_hz"] as? Double) ?? Double(cluster["freq_hz"] as? Int64 ?? 0)
                    let mhz = freqHz > 0 ? freqHz / 1_000_000.0 : nil
                    let idleRatio = cluster["idle_ratio"] as? Double
                    let activePct = idleRatio.map { min(100.0, max(0.0, (1.0 - $0) * 100.0)) }

                    if name.hasPrefix("E") {
                        ePct = activePct
                        eFreq = mhz
                    } else if name.hasPrefix("P") {
                        pPct = activePct
                        pFreq = mhz
                    }
                }
            }
        }

        var gpuPct: Double?
        var gpuFreq: Double?
        if let gpu = root["gpu"] as? [String: Any] {
            let freqHz = (gpu["freq_hz"] as? Double) ?? Double(gpu["freq_hz"] as? Int64 ?? 0)
            if freqHz > 0 { gpuFreq = freqHz / 1_000_000.0 }
            if let idleRatio = gpu["idle_ratio"] as? Double {
                gpuPct = min(100.0, max(0.0, (1.0 - idleRatio) * 100.0))
            }
            if gpuW == nil {
                gpuW = mwToWatts(gpu["gpu_power"]) ?? energyToWatts(gpu["gpu_energy"])
            }
        }

        var thermal: ThermalLevel?
        if let pressure = (root["thermal_pressure"] as? String)?.lowercased() {
            switch pressure {
            case "nominal": thermal = .nominal
            case "moderate", "fair": thermal = .fair
            case "heavy", "serious": thermal = .serious
            case "trapping", "sleeping", "critical": thermal = .critical
            default: break
            }
        }

        return PowermetricsParsedSample(
            cpuWatts: cpuW,
            gpuWatts: gpuW,
            aneWatts: aneW,
            dramWatts: dramW,
            packageWatts: pkgW,
            eClusterPercent: ePct,
            pClusterPercent: pPct,
            eClusterFreqMHz: eFreq,
            pClusterFreqMHz: pFreq,
            gpuUtilizationPercent: gpuPct,
            gpuFreqMHz: gpuFreq,
            thermalPressure: thermal
        )
    }
}

public struct RollingPowerWindow: Sendable {
    private struct Entry: Sendable {
        let timestamp: Date
        let watts: Double
    }

    private var entries: [Entry] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 600) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func append(watts: Double, at timestamp: Date = Date(), windowSeconds: TimeInterval) -> Double {
        let clampedWindow = max(1.0, min(300.0, windowSeconds))
        entries.append(Entry(timestamp: timestamp, watts: watts))

        let cutoff = timestamp.addingTimeInterval(-clampedWindow)
        entries.removeAll { $0.timestamp < cutoff }
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }

        let sum = entries.reduce(0.0) { $0 + $1.watts }
        return entries.isEmpty ? watts : (sum / Double(entries.count))
    }
}

public actor AppleSiliconTelemetryMonitor {
    private let hardwareProfile: HardwareProfile
    private let sampler: RootlessIOReportSampler
    private var previousTicks: [MachCPUTickSample]?
    private var previousIOReportBaseline: RootlessIOReportSampler.Baseline?
    private var rollingPower = RollingPowerWindow()
    private var history: [AppleSiliconTelemetrySnapshot] = []
    private let maxHistoryCount: Int

    public init(
        hardwareProfile: HardwareProfile = HardwareProfileDetector.detect(),
        maxHistoryCount: Int = 120
    ) {
        self.hardwareProfile = hardwareProfile
        self.sampler = RootlessIOReportSampler()
        self.maxHistoryCount = max(10, min(600, maxHistoryCount))
        self.previousTicks = MachCPULoadCalculator.readProcessorTicks()
        self.previousIOReportBaseline = sampler.captureFullBaseline()
    }

    public func sampleNow(
        averagingWindowSeconds: Double = 30.0,
        appAllocatedOverride: UInt64? = nil
    ) -> AppleSiliconTelemetrySnapshot {
        let now = Date()
        let clampedAvgWindow = max(1.0, min(300.0, averagingWindowSeconds))

        let currentTicks = MachCPULoadCalculator.readProcessorTicks()
        let cpuUsage: (overall: Double, eCluster: Double?, pCluster: Double?, perCore: [Double])
        if let prev = previousTicks, let cur = currentTicks {
            cpuUsage = MachCPULoadCalculator.computeUsage(
                previous: prev,
                current: cur,
                eCoreCount: hardwareProfile.efficiencyCores,
                pCoreCount: hardwareProfile.performanceCores
            )
        } else {
            cpuUsage = (0.0, nil, nil, Array(repeating: 0.0, count: currentTicks?.count ?? hardwareProfile.totalCores))
        }
        if let currentTicks {
            previousTicks = currentTicks
        }

        var delta: RootlessIOReportSampler.TelemetryDelta?
        if let prevBaseline = previousIOReportBaseline {
            delta = sampler.computeDelta(since: prevBaseline)
        }
        if let nextBaseline = sampler.captureFullBaseline() {
            previousIOReportBaseline = nextBaseline
        }

        let metalInfo = MetalGPUInfoReader.read()
        let memory = MemoryTelemetryReader.read(appAllocatedOverride: appAllocatedOverride)
        let thermal = ThermalLevel(processState: ProcessInfo.processInfo.thermalState)
        let (powerSource, batteryPct) = ThermalPowerMonitor.readPowerSource()

        let cpuW = delta?.power.cpuWatts
        let gpuW = delta?.power.gpuWatts
        let aneW = delta?.power.aneWatts
        let dramW = delta?.power.dramWatts
        let pkgW = delta?.power.packageWatts

        let avgPkgW: Double?
        if let pkgW {
            avgPkgW = rollingPower.append(watts: pkgW, at: now, windowSeconds: clampedAvgWindow)
        } else {
            avgPkgW = nil
        }

        let aneUtilPct: Double? = aneW.map { min(100.0, max(0.0, ($0 / 8.0) * 100.0)) }

        let sourceKind: TelemetrySourceKind = (pkgW != nil || delta?.gpuUtilizationPercent != nil || delta?.eClusterFreqMHz != nil)
            ? .iorootless
            : .limited

        let snapshot = AppleSiliconTelemetrySnapshot(
            chipName: hardwareProfile.chipName,
            totalCores: hardwareProfile.totalCores,
            estimatedMemoryBandwidthGBs: hardwareProfile.estimatedMemoryBandwidthGBs,
            cpu: CPUTelemetry(
                overallPercent: cpuUsage.overall,
                eClusterPercent: cpuUsage.eCluster,
                pClusterPercent: cpuUsage.pCluster,
                eClusterFreqMHz: delta?.eClusterFreqMHz,
                pClusterFreqMHz: delta?.pClusterFreqMHz,
                perCorePercent: cpuUsage.perCore,
                eCoreCount: hardwareProfile.efficiencyCores,
                pCoreCount: hardwareProfile.performanceCores
            ),
            gpu: GPUTelemetry(
                name: metalInfo.name,
                utilizationPercent: delta?.gpuUtilizationPercent,
                freqMHz: delta?.gpuFreqMHz,
                allocatedBytes: metalInfo.allocatedBytes,
                recommendedMaxBytes: metalInfo.recommendedMaxBytes
            ),
            ane: ANETelemetry(
                utilizationPercent: aneUtilPct,
                powerWatts: aneW
            ),
            power: PowerTelemetry(
                cpuWatts: cpuW,
                gpuWatts: gpuW,
                aneWatts: aneW,
                dramWatts: dramW,
                packageWatts: pkgW,
                averagePackageWatts: avgPkgW,
                averagingWindowSeconds: clampedAvgWindow,
                source: sourceKind
            ),
            memory: memory,
            thermalLevel: thermal,
            powerSource: powerSource,
            batteryPercent: batteryPct,
            timestamp: now
        )

        history.append(snapshot)
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }

        return snapshot
    }

    public func recentHistory(limit: Int = 60) -> [AppleSiliconTelemetrySnapshot] {
        let clamped = max(1, min(maxHistoryCount, limit))
        return Array(history.suffix(clamped))
    }

    public func stream(
        interval: TimeInterval = 1.0,
        averagingWindowSeconds: Double = 30.0
    ) -> AsyncStream<AppleSiliconTelemetrySnapshot> {
        let clampedInterval = max(0.2, min(60.0, interval))
        return AsyncStream { continuation in
            let task = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else {
                        continuation.finish()
                        return
                    }
                    let snap = await self.sampleNow(averagingWindowSeconds: averagingWindowSeconds)
                    continuation.yield(snap)
                    try? await Task.sleep(nanoseconds: UInt64(clampedInterval * 1_000_000_000))
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}
