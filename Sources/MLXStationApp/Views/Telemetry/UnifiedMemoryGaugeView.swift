import SwiftUI
import Charts
import MLXCore

public struct MemorySegment: Identifiable {
    public let id = UUID()
    public let label: String
    public let bytes: UInt64
    public let color: Color

    public init(label: String, bytes: UInt64, color: Color) {
        self.label = label
        self.bytes = bytes
        self.color = color
    }
}

public struct UnifiedMemoryGaugeView: View {
    let metrics: SystemMetrics
    let activeModelName: String?
    let hardwareMemory: MemoryTelemetry?

    public init(metrics: SystemMetrics, activeModelName: String?, hardwareMemory: MemoryTelemetry? = nil) {
        self.metrics = metrics
        self.activeModelName = activeModelName
        self.hardwareMemory = hardwareMemory
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "telemetry.memory.title"))
                    .font(.headline)
                Spacer()
                pressureIndicator
            }

            HStack(spacing: 24) {
                // Donut Chart
                Chart(memorySegments) { segment in
                    SectorMark(
                        angle: .value("Bytes", segment.bytes),
                        innerRadius: .ratio(0.65),
                        angularInset: 1.5
                    )
                    .cornerRadius(4)
                    .foregroundStyle(segment.color)
                }
                .frame(width: 140, height: 140)

                // Legend and numbers
                VStack(alignment: .leading, spacing: 10) {
                    legendRow(
                        title: String(localized: "telemetry.memory.model"),
                        bytes: metrics.appAllocatedMemoryBytes,
                        color: .blue
                    )
                    legendRow(
                        title: String(localized: "telemetry.memory.system"),
                        bytes: metrics.usedMemoryBytes > metrics.appAllocatedMemoryBytes
                            ? metrics.usedMemoryBytes - metrics.appAllocatedMemoryBytes
                            : 0,
                        color: .orange
                    )
                    legendRow(
                        title: String(localized: "telemetry.memory.free"),
                        bytes: freeBytes,
                        color: .green
                    )

                    Divider()

                    HStack {
                        Text("Total RAM:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(formatGB(metrics.totalMemoryBytes))
                            .font(.caption)
                            .fontWeight(.bold)
                    }

                    if let hwMem = hardwareMemory {
                        HStack(spacing: 8) {
                            Text("Swap: \(formatGB(hwMem.swapUsedBytes)) / \(formatGB(hwMem.swapTotalBytes))")
                            Text("·")
                            Text("Wired: \(formatGB(hwMem.wiredBytes))")
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var freeBytes: UInt64 {
        metrics.totalMemoryBytes > metrics.usedMemoryBytes
            ? metrics.totalMemoryBytes - metrics.usedMemoryBytes
            : 0
    }

    private var memorySegments: [MemorySegment] {
        let appBytes = metrics.appAllocatedMemoryBytes
        let sysBytes = metrics.usedMemoryBytes > appBytes ? metrics.usedMemoryBytes - appBytes : 0
        return [
            MemorySegment(label: "Model", bytes: max(appBytes, 1), color: .blue),
            MemorySegment(label: "System", bytes: max(sysBytes, 1), color: .orange),
            MemorySegment(label: "Free", bytes: max(freeBytes, 1), color: .green)
        ]
    }

    @ViewBuilder
    private var pressureIndicator: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(metrics.isUnderMemoryPressure ? .red : .green)
                .frame(width: 8, height: 8)
            Text(metrics.isUnderMemoryPressure ? String(localized: "telemetry.pressure.critical") : String(localized: "telemetry.pressure.normal"))
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(metrics.isUnderMemoryPressure ? .red : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(metrics.isUnderMemoryPressure ? Color.red.opacity(0.12) : Color.secondary.opacity(0.1), in: Capsule())
    }

    @ViewBuilder
    private func legendRow(title: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(formatGB(bytes))
                .font(.caption)
                .monospacedDigit()
                .fontWeight(.medium)
        }
    }

    private func formatGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / (1024 * 1024 * 1024)
        return String(format: "%.1f GB", gb)
    }
}
