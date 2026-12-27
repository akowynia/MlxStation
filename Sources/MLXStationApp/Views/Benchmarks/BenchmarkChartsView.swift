import SwiftUI
import Charts
import MLXCore

public enum BenchmarkChartMetric: String, CaseIterable, Identifiable {
    case decodeTps = "decode_tps"
    case ttftMs = "ttft_ms"
    case prefillTps = "prefill_tps"
    case peakMemory = "peak_memory"

    public var id: String { rawValue }
}

public struct BenchmarkChartsView: View {
    public let results: [BenchmarkResultRecord]
    public let hardware: HardwareProfile
    @Binding var selectedMetric: BenchmarkChartMetric

    private struct ChartEntry: Identifiable {
        let id: String
        let label: String
        let series: String
        let value: Double
    }

    public init(
        results: [BenchmarkResultRecord],
        hardware: HardwareProfile,
        selectedMetric: Binding<BenchmarkChartMetric>
    ) {
        self.results = results
        self.hardware = hardware
        self._selectedMetric = selectedMetric
    }

    private var completedResults: [BenchmarkResultRecord] {
        Array(results.filter { $0.resultStatus == .completed }.prefix(12))
    }

    private func shortLabel(for result: BenchmarkResultRecord) -> String {
        let base = result.modelId.components(separatedBy: "/").last ?? result.modelId
        let profileSuffix = result.profileLabel == "Default" ? "" : " (\(result.profileLabel))"
        return "\(base)\(profileSuffix)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "benchmark.charts.title"))
                    .font(.headline)

                Spacer()

                Picker("", selection: $selectedMetric) {
                    Text(String(localized: "benchmark.metric.decode_tps")).tag(BenchmarkChartMetric.decodeTps)
                    Text(String(localized: "benchmark.metric.ttft")).tag(BenchmarkChartMetric.ttftMs)
                    Text(String(localized: "benchmark.metric.prefill_tps")).tag(BenchmarkChartMetric.prefillTps)
                    Text(String(localized: "benchmark.metric.peak_ram")).tag(BenchmarkChartMetric.peakMemory)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 460)
            }

            if completedResults.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(String(localized: "benchmark.charts.empty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                chartContent
                    .frame(height: 240)
            }
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var chartContent: some View {
        switch selectedMetric {
        case .decodeTps:
            let entries: [ChartEntry] = completedResults.flatMap { r in
                let label = shortLabel(for: r)
                var items = [ChartEntry(
                    id: "\(r.id)-measured",
                    label: label,
                    series: String(localized: "benchmark.series.measured"),
                    value: r.generationTps
                )]
                if let est = r.llmfitEstimatedTps, est > 0 {
                    items.append(ChartEntry(
                        id: "\(r.id)-llmfit",
                        label: label,
                        series: String(localized: "benchmark.series.llmfit_est"),
                        value: est
                    ))
                }
                return items
            }

            Chart(entries) { entry in
                BarMark(
                    x: .value("Model", entry.label),
                    y: .value("tok/s", entry.value)
                )
                .foregroundStyle(by: .value("Source", entry.series))
                .position(by: .value("Source", entry.series))
                .cornerRadius(4)
                .annotation(position: .top) {
                    Text(String(format: "%.0f", entry.value))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .chartForegroundStyleScale([
                String(localized: "benchmark.series.measured"): Color.accentColor,
                String(localized: "benchmark.series.llmfit_est"): Color.orange.opacity(0.75)
            ])
            .chartYAxisLabel("tok/s")

        case .ttftMs:
            Chart(completedResults) { r in
                BarMark(
                    x: .value("Model", shortLabel(for: r)),
                    y: .value("ms", r.ttftMs)
                )
                .foregroundStyle(Color.purple.gradient)
                .cornerRadius(4)
                .annotation(position: .top) {
                    Text(String(format: "%.0f ms", r.ttftMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxisLabel("ms")

        case .prefillTps:
            Chart(completedResults) { r in
                BarMark(
                    x: .value("Model", shortLabel(for: r)),
                    y: .value("tok/s", r.promptEvalTps)
                )
                .foregroundStyle(Color.teal.gradient)
                .cornerRadius(4)
                .annotation(position: .top) {
                    Text(String(format: "%.0f", r.promptEvalTps))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxisLabel("tok/s")

        case .peakMemory:
            let usableGB = Double(hardware.usableVRAMBytes) / (1024.0 * 1024.0 * 1024.0)
            Chart {
                ForEach(completedResults) { r in
                    let ramGB = Double(r.peakMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
                    BarMark(
                        x: .value("Model", shortLabel(for: r)),
                        y: .value("GB", ramGB)
                    )
                    .foregroundStyle(ramGB > usableGB ? Color.red.gradient : Color.blue.gradient)
                    .cornerRadius(4)
                    .annotation(position: .top) {
                        Text(String(format: "%.2f GB", ramGB))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                RuleMark(y: .value("Recommended Max VRAM", usableGB))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.orange)
                    .annotation(position: .top, alignment: .trailing) {
                        Text(String(format: "Recommended Max: %.1f GB", usableGB))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
            }
            .chartYAxisLabel("GB")
        }
    }
}
