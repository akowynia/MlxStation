import SwiftUI
import Charts
import MLXCore

public struct FluidTopHardwareView: View {
    let snapshot: AppleSiliconTelemetrySnapshot?
    let history: [AppleSiliconTelemetrySnapshot]
    @Binding var refreshIntervalSeconds: Double
    @UIState private var showPerCoreDetails: Bool = false

    public init(
        snapshot: AppleSiliconTelemetrySnapshot?,
        history: [AppleSiliconTelemetrySnapshot],
        refreshIntervalSeconds: Binding<Double>
    ) {
        self.snapshot = snapshot
        self.history = history
        self._refreshIntervalSeconds = refreshIntervalSeconds
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerBar

            if let snap = snapshot {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                    spacing: 16
                ) {
                    cpuCard(snap)
                    gpuCard(snap)
                    aneCard(snap)
                    powerCard(snap)
                }

                if showPerCoreDetails && !snap.cpu.perCorePercent.isEmpty {
                    perCoreGridCard(snap.cpu)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(String(localized: "telemetry.fluidtop.sampling"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 90)
                .cardChrome()
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(String(localized: "telemetry.fluidtop.title"))
                        .font(.headline)
                    if let snap = snapshot {
                        Text("\(snap.chipName) · \(snap.cpu.eCoreCount)E+\(snap.cpu.pCoreCount)P · ~\(Int(snap.estimatedMemoryBandwidthGBs)) GB/s")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if let snap = snapshot {
                thermalBadge(snap.thermalLevel)
                powerSourceBadge(source: snap.powerSource, batteryPercent: snap.batteryPercent)
            }

            Toggle(String(localized: "telemetry.fluidtop.show_cores"), isOn: $showPerCoreDetails)
                .toggleStyle(.checkbox)
                .font(.caption)

            Picker("", selection: $refreshIntervalSeconds) {
                Text("0.5s").tag(0.5)
                Text("1s").tag(1.0)
                Text("2s").tag(2.0)
            }
            .pickerStyle(.segmented)
            .frame(width: 130)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private func cpuCard(_ snap: AppleSiliconTelemetrySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("CPU", systemImage: "cpu")
                    .font(.headline)
                Spacer()
                Text(String(format: "%.1f%%", snap.cpu.overallPercent))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(metricColor(snap.cpu.overallPercent))
            }

            if let ePct = snap.cpu.eClusterPercent {
                clusterBarRow(
                    title: "E-Cluster (\(snap.cpu.eCoreCount)C)",
                    percent: ePct,
                    freqMHz: snap.cpu.eClusterFreqMHz,
                    tint: .teal
                )
            }

            if let pPct = snap.cpu.pClusterPercent {
                clusterBarRow(
                    title: "P-Cluster (\(snap.cpu.pCoreCount)C)",
                    percent: pPct,
                    freqMHz: snap.cpu.pClusterFreqMHz,
                    tint: .blue
                )
            }

            sparkChart(
                values: history.map { $0.cpu.overallPercent },
                maxY: 100.0,
                color: .blue
            )
        }
        .cardChrome()
    }

    @ViewBuilder
    private func gpuCard(_ snap: AppleSiliconTelemetrySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("GPU", systemImage: "square.grid.3x3.fill")
                    .font(.headline)
                Spacer()
                if let util = snap.gpu.utilizationPercent {
                    Text(String(format: "%.1f%%", util))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(metricColor(util))
                } else {
                    Text("N/A")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(snap.gpu.name ?? "Apple GPU")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let freq = snap.gpu.freqMHz {
                    Text(String(format: "%.0f MHz", freq))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: min(100.0, max(0.0, snap.gpu.utilizationPercent ?? 0.0)), total: 100.0)
                .tint(.purple)

            HStack {
                Text(String(localized: "telemetry.fluidtop.metal_allocated"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(formatBytes(snap.gpu.allocatedBytes)) / \(formatBytes(snap.gpu.recommendedMaxBytes))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            sparkChart(
                values: history.compactMap { $0.gpu.utilizationPercent },
                maxY: 100.0,
                color: .purple
            )
        }
        .cardChrome()
    }

    @ViewBuilder
    private func aneCard(_ snap: AppleSiliconTelemetrySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Apple Neural Engine", systemImage: "brain.head.profile")
                    .font(.headline)
                Spacer()
                if let aneW = snap.ane.powerWatts {
                    Text(String(format: "%.2f W", aneW))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.mint)
                } else {
                    Text("N/A")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(String(localized: "telemetry.fluidtop.ane_activity"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let pct = snap.ane.utilizationPercent {
                    Text(String(format: "%.1f%%", pct))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: min(100.0, max(0.0, snap.ane.utilizationPercent ?? 0.0)), total: 100.0)
                .tint(.mint)

            sparkChart(
                values: history.compactMap { $0.ane.utilizationPercent },
                maxY: 100.0,
                color: .mint
            )
        }
        .cardChrome()
    }

    @ViewBuilder
    private func powerCard(_ snap: AppleSiliconTelemetrySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(String(localized: "telemetry.fluidtop.power"), systemImage: "bolt.fill")
                    .font(.headline)
                Spacer()
                if let pkg = snap.power.packageWatts {
                    Text(String(format: "%.2f W", pkg))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.orange)
                } else {
                    Text("N/A")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                powerPill("CPU", watts: snap.power.cpuWatts, color: .blue)
                powerPill("GPU", watts: snap.power.gpuWatts, color: .purple)
                powerPill("ANE", watts: snap.power.aneWatts, color: .mint)
                powerPill("DRAM", watts: snap.power.dramWatts, color: .orange)
            }

            if let avg = snap.power.averagePackageWatts {
                HStack {
                    Text(String(format: String(localized: "telemetry.fluidtop.avg_power"), Int(snap.power.averagingWindowSeconds)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f W", avg))
                        .font(.caption.monospacedDigit())
                        .fontWeight(.semibold)
                }
            }

            let pkgValues = history.compactMap { $0.power.packageWatts }
            sparkChart(
                values: pkgValues,
                maxY: max(25.0, (pkgValues.max() ?? 25.0) * 1.15),
                color: .orange
            )
        }
        .cardChrome()
    }

    @ViewBuilder
    private func perCoreGridCard(_ cpu: CPUTelemetry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "telemetry.fluidtop.cores_title"))
                .font(.headline)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 120), spacing: 10)],
                spacing: 8
            ) {
                ForEach(Array(cpu.perCorePercent.enumerated()), id: \.offset) { idx, pct in
                    let isECore = idx < cpu.eCoreCount
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(isECore ? "E" : "P")\(idx)")
                                .font(.caption2.monospaced())
                                .fontWeight(.semibold)
                                .foregroundStyle(isECore ? .teal : .blue)
                            Spacer()
                            Text(String(format: "%.0f%%", pct))
                                .font(.caption2.monospacedDigit())
                        }
                        ProgressView(value: min(100.0, max(0.0, pct)), total: 100.0)
                            .tint(metricColor(pct))
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .cardChrome()
    }

    @ViewBuilder
    private func clusterBarRow(title: String, percent: Double, freqMHz: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let freq = freqMHz {
                    Text(String(format: "%.0f MHz", freq))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(String(format: "%.1f%%", percent))
                    .font(.caption.monospacedDigit())
                    .fontWeight(.medium)
            }
            ProgressView(value: min(100.0, max(0.0, percent)), total: 100.0)
                .tint(tint)
        }
    }

    @ViewBuilder
    private func powerPill(_ label: String, watts: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(watts.map { String(format: "%.1fW", $0) } ?? "-")
                .font(.caption.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func sparkChart(values: [Double], maxY: Double, color: Color) -> some View {
        let points = Array(values.suffix(40)).enumerated().map { (idx: $0.offset, val: $0.element) }
        Chart(points, id: \.idx) { pt in
            LineMark(
                x: .value("Sample", pt.idx),
                y: .value("Value", pt.val)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(color)

            AreaMark(
                x: .value("Sample", pt.idx),
                y: .value("Value", pt.val)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(
                LinearGradient(
                    colors: [color.opacity(0.28), color.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .chartYScale(domain: 0...max(1.0, maxY))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 54)
    }

    @ViewBuilder
    private func thermalBadge(_ level: ThermalLevel) -> some View {
        let color: Color = {
            switch level {
            case .nominal: return .green
            case .fair: return .yellow
            case .serious: return .orange
            case .critical: return .red
            }
        }()
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(level.rawValue.capitalized)
                .font(.caption)
                .fontWeight(.medium)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func powerSourceBadge(source: PowerSourceKind, batteryPercent: Int?) -> some View {
        let icon = source == .battery ? "battery.75" : "powerplug.fill"
        let text: String = {
            switch source {
            case .acPower: return batteryPercent.map { "AC \($0)%" } ?? "AC"
            case .battery: return batteryPercent.map { "\($0)%" } ?? "Battery"
            case .unknown: return "Power"
            }
        }()
        Label(text, systemImage: icon)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.1), in: Capsule())
    }

    private func metricColor(_ pct: Double) -> Color {
        if pct >= 85.0 { return .red }
        if pct >= 55.0 { return .orange }
        return .green
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.0f MB", mb)
    }
}

private extension View {
    func cardChrome() -> some View {
        self
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )
    }
}
