import Foundation
import MLXCore

public struct FluidTopInferenceStatus: Sendable, Equatable {
    public let isDaemonOnline: Bool
    public let activeModel: String?
    public let engine: String?
    public let status: String?
    public let vramBytes: Int64?
    public let activeRequests: Int

    public init(
        isDaemonOnline: Bool,
        activeModel: String? = nil,
        engine: String? = nil,
        status: String? = nil,
        vramBytes: Int64? = nil,
        activeRequests: Int = 0
    ) {
        self.isDaemonOnline = isDaemonOnline
        self.activeModel = activeModel
        self.engine = engine
        self.status = status
        self.vramBytes = vramBytes
        self.activeRequests = activeRequests
    }
}

public enum FluidTopRenderer {
    private static let sparkChars: [Character] = [" ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

    public static func render(
        snapshot: AppleSiliconTelemetrySnapshot,
        history: [AppleSiliconTelemetrySnapshot],
        inference: FluidTopInferenceStatus?,
        showCores: Bool,
        paused: Bool = false,
        width: Int = 88,
        useColor: Bool = ANSIColor.isColorSupported,
        interactiveHints: Bool = true
    ) -> String {
        let w = max(56, min(140, width))
        let divider = String(repeating: "─", count: w)
        var lines: [String] = []

        // Header
        let bwStr = String(format: "%.0f GB/s", snapshot.estimatedMemoryBandwidthGBs)
        let coresStr = "\(snapshot.cpu.eCoreCount)E+\(snapshot.cpu.pCoreCount)P"
        let title = "FLUIDTOP · \(snapshot.chipName) (\(coresStr), ~\(bwStr))"
        let thermalStr = "Thermal: \(snapshot.thermalLevel.rawValue.uppercased())"
        let powerSrcStr: String
        switch snapshot.powerSource {
        case .acPower:
            powerSrcStr = snapshot.batteryPercent.map { "AC (\($0)%)" } ?? "AC"
        case .battery:
            powerSrcStr = snapshot.batteryPercent.map { "BAT \($0)%" } ?? "BAT"
        case .unknown:
            powerSrcStr = "PWR ?"
        }
        let modeBadge = "[\(snapshot.power.source.rawValue)]" + (paused ? " [PAUSED]" : "")
        let headerLine = "\(styled(title, color: .cyan, bold: true, useColor: useColor))  \(thermalBadge(snapshot.thermalLevel, text: thermalStr, useColor: useColor))  \(powerSrcStr)  \(styled(modeBadge, color: .gray, bold: false, useColor: useColor))"
        lines.append(headerLine)
        lines.append(styled(divider, color: .gray, bold: false, useColor: useColor))

        // CPU Cluster Section
        let barW = max(14, min(28, w / 4))
        let sparkW = max(10, min(24, w / 5))
        let cpuHistory = history.map { $0.cpu.overallPercent }
        let cpuSpark = renderSparkline(values: cpuHistory, maxValue: 100.0, width: sparkW)
        lines.append(
            formatRow(
                label: "CPU Total",
                percent: snapshot.cpu.overallPercent,
                detail: "\(snapshot.totalCores) cores",
                sparkline: cpuSpark,
                barWidth: barW,
                useColor: useColor
            )
        )

        if let ePct = snapshot.cpu.eClusterPercent {
            let eFreq = snapshot.cpu.eClusterFreqMHz.map { String(format: " · %.0f MHz", $0) } ?? ""
            let eSpark = renderSparkline(values: history.compactMap { $0.cpu.eClusterPercent }, maxValue: 100.0, width: sparkW)
            lines.append(
                formatRow(
                    label: "E-Cluster",
                    percent: ePct,
                    detail: "\(snapshot.cpu.eCoreCount)C\(eFreq)",
                    sparkline: eSpark,
                    barWidth: barW,
                    useColor: useColor
                )
            )
        }

        if let pPct = snapshot.cpu.pClusterPercent {
            let pFreq = snapshot.cpu.pClusterFreqMHz.map { String(format: " · %.0f MHz", $0) } ?? ""
            let pSpark = renderSparkline(values: history.compactMap { $0.cpu.pClusterPercent }, maxValue: 100.0, width: sparkW)
            lines.append(
                formatRow(
                    label: "P-Cluster",
                    percent: pPct,
                    detail: "\(snapshot.cpu.pCoreCount)C\(pFreq)",
                    sparkline: pSpark,
                    barWidth: barW,
                    useColor: useColor
                )
            )
        }

        if showCores && !snapshot.cpu.perCorePercent.isEmpty {
            lines.append(contentsOf: renderCoreGrid(perCore: snapshot.cpu.perCorePercent, eCount: snapshot.cpu.eCoreCount, width: w, useColor: useColor))
        }

        // GPU & ANE Section
        let gpuLabel = snapshot.gpu.name ?? "Apple GPU"
        let gpuPct = snapshot.gpu.utilizationPercent
        let gpuFreqStr = snapshot.gpu.freqMHz.map { String(format: "%.0f MHz · ", $0) } ?? ""
        let gpuMemStr = formatBytes(snapshot.gpu.allocatedBytes)
        let gpuSpark = renderSparkline(values: history.compactMap { $0.gpu.utilizationPercent }, maxValue: 100.0, width: sparkW)
        lines.append(
            formatRow(
                label: "GPU",
                percent: gpuPct,
                detail: "\(gpuFreqStr)Metal \(gpuMemStr) (\(gpuLabel))",
                sparkline: gpuSpark,
                barWidth: barW,
                useColor: useColor
            )
        )

        let anePowerStr = snapshot.ane.powerWatts.map { String(format: "%.2f W", $0) } ?? "N/A"
        let aneSpark = renderSparkline(values: history.compactMap { $0.ane.utilizationPercent }, maxValue: 100.0, width: sparkW)
        lines.append(
            formatRow(
                label: "ANE",
                percent: snapshot.ane.utilizationPercent,
                detail: "Power \(anePowerStr)",
                sparkline: aneSpark,
                barWidth: barW,
                useColor: useColor
            )
        )

        lines.append(styled(divider, color: .gray, bold: false, useColor: useColor))

        // Memory & Swap
        let memTotal = max(snapshot.memory.totalBytes, 1)
        let memPct = min(100.0, max(0.0, (Double(snapshot.memory.usedBytes) / Double(memTotal)) * 100.0))
        let memDetail = "\(formatBytes(snapshot.memory.usedBytes)) / \(formatBytes(snapshot.memory.totalBytes)) (Wired \(formatBytes(snapshot.memory.wiredBytes)), Comp \(formatBytes(snapshot.memory.compressedBytes)))"
        let memPressure = snapshot.memory.isUnderPressure ? "PRESSURE" : "OK"
        lines.append(
            formatRow(
                label: "RAM",
                percent: memPct,
                detail: "\(memDetail) [\(memPressure)]",
                sparkline: "",
                barWidth: barW,
                useColor: useColor
            )
        )

        let swapPct: Double? = snapshot.memory.swapTotalBytes > 0
            ? min(100.0, (Double(snapshot.memory.swapUsedBytes) / Double(snapshot.memory.swapTotalBytes)) * 100.0)
            : 0.0
        let swapDetail = "\(formatBytes(snapshot.memory.swapUsedBytes)) / \(formatBytes(snapshot.memory.swapTotalBytes))"
        lines.append(
            formatRow(
                label: "Swap",
                percent: swapPct,
                detail: swapDetail,
                sparkline: "",
                barWidth: barW,
                useColor: useColor
            )
        )

        // Power Section
        lines.append(styled(divider, color: .gray, bold: false, useColor: useColor))
        let pkgStr = formatWatts(snapshot.power.packageWatts)
        let avgStr = formatWatts(snapshot.power.averagePackageWatts)
        let cpuWStr = formatWatts(snapshot.power.cpuWatts)
        let gpuWStr = formatWatts(snapshot.power.gpuWatts)
        let aneWStr = formatWatts(snapshot.power.aneWatts)
        let dramWStr = formatWatts(snapshot.power.dramWatts)
        let pkgSpark = renderSparkline(
            values: history.compactMap { $0.power.packageWatts },
            maxValue: max(30.0, history.compactMap { $0.power.packageWatts }.max() ?? 30.0),
            width: sparkW
        )
        lines.append(
            "\(styled("Power", color: .cyan, bold: true, useColor: useColor))      Pkg: \(styled(pkgStr, color: .yellow, bold: true, useColor: useColor))  Avg(\(Int(snapshot.power.averagingWindowSeconds))s): \(avgStr)  |  CPU: \(cpuWStr)  GPU: \(gpuWStr)  ANE: \(aneWStr)  DRAM: \(dramWStr)  \(pkgSpark)"
        )

        // MLX Daemon Section
        if let inf = inference {
            lines.append(styled(divider, color: .gray, bold: false, useColor: useColor))
            if inf.isDaemonOnline {
                let modelText = inf.activeModel ?? "None"
                let engineText = inf.engine ?? "-"
                let statusText = inf.status ?? "idle"
                let vramText = inf.vramBytes.map { formatBytes(UInt64(max(0, $0))) } ?? "-"
                lines.append(
                    "\(styled("MLX Engine", color: .magenta, bold: true, useColor: useColor))  Model: \(modelText)  |  Engine: \(engineText)  |  Status: \(statusText)  |  VRAM: \(vramText)  |  Reqs: \(inf.activeRequests)"
                )
            } else {
                lines.append(
                    "\(styled("MLX Engine", color: .gray, bold: true, useColor: useColor))  Daemon offline (local hardware telemetry mode)"
                )
            }
        }

        if interactiveHints {
            lines.append(styled(divider, color: .gray, bold: false, useColor: useColor))
            lines.append(styled("[q] Quit   [c] Toggle Cores   [p] Pause/Resume", color: .gray, bold: false, useColor: useColor))
        }

        return lines.joined(separator: "\n")
    }

    public static func renderGaugeBar(percent: Double?, width: Int, useColor: Bool) -> String {
        let clampedW = max(6, width)
        guard let pct = percent, pct.isFinite else {
            let dashes = String(repeating: "-", count: clampedW)
            return "[\(dashes)]   N/A"
        }
        let clampedPct = min(100.0, max(0.0, pct))
        let filled = Int((clampedPct / 100.0 * Double(clampedW)).rounded())
        let safeFilled = min(clampedW, max(0, filled))
        let empty = clampedW - safeFilled
        let bar = String(repeating: "█", count: safeFilled) + String(repeating: "░", count: empty)
        let pctLabel = String(format: "%5.1f%%", clampedPct)

        let color: ANSIColor
        if clampedPct >= 85.0 {
            color = .red
        } else if clampedPct >= 55.0 {
            color = .yellow
        } else {
            color = .green
        }
        return "[\(styled(bar, color: color, bold: false, useColor: useColor))] \(styled(pctLabel, color: color, bold: true, useColor: useColor))"
    }

    public static func renderSparkline(values: [Double], maxValue: Double, width: Int) -> String {
        guard width > 0, !values.isEmpty else { return "" }
        let slice = Array(values.suffix(width))
        let safeMax = max(1e-6, maxValue)
        var result = ""
        result.reserveCapacity(slice.count)
        for v in slice {
            let clamped = min(safeMax, max(0.0, v.isFinite ? v : 0.0))
            let ratio = clamped / safeMax
            let idx = min(sparkChars.count - 1, max(0, Int((ratio * Double(sparkChars.count - 1)).rounded())))
            result.append(sparkChars[idx])
        }
        return result
    }

    private static func formatRow(
        label: String,
        percent: Double?,
        detail: String,
        sparkline: String,
        barWidth: Int,
        useColor: Bool
    ) -> String {
        let paddedLabel = label.padding(toLength: 10, withPad: " ", startingAt: 0)
        let gauge = renderGaugeBar(percent: percent, width: barWidth, useColor: useColor)
        let sparkPart = sparkline.isEmpty ? "" : " \(styled(sparkline, color: .cyan, bold: false, useColor: useColor))"
        return "\(styled(paddedLabel, color: .white, bold: true, useColor: useColor)) \(gauge)\(sparkPart)  \(detail)"
    }

    private static func renderCoreGrid(perCore: [Double], eCount: Int, width: Int, useColor: Bool) -> [String] {
        let colCount = width >= 100 ? 4 : 2
        var rows: [String] = []
        var currentCells: [String] = []
        for (idx, pct) in perCore.enumerated() {
            let tag = idx < eCount ? "E" : "P"
            let cell = String(format: "%@%-2d %@ %5.1f%%", tag, idx, miniBar(pct), pct)
            currentCells.append(styled(cell, color: pct >= 85 ? .red : (pct >= 55 ? .yellow : .green), bold: false, useColor: useColor))
            if currentCells.count == colCount {
                rows.append("  " + currentCells.joined(separator: "   "))
                currentCells.removeAll()
            }
        }
        if !currentCells.isEmpty {
            rows.append("  " + currentCells.joined(separator: "   "))
        }
        return rows
    }

    private static func miniBar(_ pct: Double) -> String {
        let clamped = min(100.0, max(0.0, pct))
        let filled = min(8, max(0, Int((clamped / 100.0 * 8.0).rounded())))
        return "[" + String(repeating: "█", count: filled) + String(repeating: "░", count: 8 - filled) + "]"
    }

    private static func thermalBadge(_ level: ThermalLevel, text: String, useColor: Bool) -> String {
        switch level {
        case .nominal: return styled(text, color: .green, bold: true, useColor: useColor)
        case .fair: return styled(text, color: .yellow, bold: true, useColor: useColor)
        case .serious, .critical: return styled(text, color: .red, bold: true, useColor: useColor)
        }
    }

    private static func formatWatts(_ watts: Double?) -> String {
        guard let w = watts, w.isFinite else { return "N/A" }
        return String(format: "%.2fW", w)
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.0f MB", mb)
    }

    private static func styled(_ text: String, color: ANSIColor, bold: Bool, useColor: Bool) -> String {
        guard useColor else { return text }
        let boldPrefix = bold ? ANSIColor.bold.rawValue : ""
        return "\(boldPrefix)\(color.rawValue)\(text)\(ANSIColor.reset.rawValue)"
    }
}
