import SwiftUI
import MLXCore

public struct LLMFitBadgeView: View {
    public let estimate: LLMFitEstimate
    public let compact: Bool

    @UIState private var showDetails: Bool = false

    public init(estimate: LLMFitEstimate, compact: Bool = true) {
        self.estimate = estimate
        self.compact = compact
    }

    private var tierColor: Color {
        switch estimate.fitTier {
        case .perfect: return .green
        case .good: return .blue
        case .marginal: return .orange
        case .tooTight: return .red
        }
    }

    private var tierLabel: String {
        switch estimate.fitTier {
        case .perfect: return String(localized: "llmfit.tier.perfect")
        case .good: return String(localized: "llmfit.tier.good")
        case .marginal: return String(localized: "llmfit.tier.marginal")
        case .tooTight: return String(localized: "llmfit.tier.too_tight")
        }
    }

    public var body: some View {
        Button {
            showDetails.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(tierColor)
                    .frame(width: 7, height: 7)

                Text(tierLabel)
                    .fontWeight(.semibold)

                Text("•")

                Text(String(format: "~%.0f tok/s", estimate.estimatedTps))
                    .monospacedDigit()

                if !compact {
                    Text("•")
                    Text(String(format: "~%.1f GB", estimate.estimatedMemoryGB))
                        .monospacedDigit()
                }

                Text("(\(estimate.attributionLabel))")
                    .foregroundStyle(.secondary)
            }
            .font(.caption2)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tierColor.opacity(0.12), in: Capsule())
            .foregroundStyle(tierColor)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(String(localized: "llmfit.popover.title"), systemImage: "cpu")
                        .font(.headline)
                    Spacer()
                    Text(tierLabel)
                        .font(.caption)
                        .fontWeight(.bold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(tierColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(tierColor)
                }

                Text(String(localized: "llmfit.popover.attribution"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text(String(localized: "llmfit.metric.est_speed"))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f tok/s", estimate.estimatedTps))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    GridRow {
                        Text(String(localized: "llmfit.metric.est_ram"))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.2f GB", estimate.estimatedMemoryGB))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    GridRow {
                        Text(String(localized: "llmfit.metric.params"))
                            .foregroundStyle(.secondary)
                        Text(estimate.isMoE
                             ? String(format: "%.1fB (%.1fB active MoE)", estimate.parameterCountB, estimate.activeParameterCountB)
                             : String(format: "%.1fB", estimate.parameterCountB))
                            .monospacedDigit()
                    }
                    GridRow {
                        Text(String(localized: "llmfit.metric.rec_quant"))
                            .foregroundStyle(.secondary)
                        Text(estimate.recommendedQuantization)
                    }
                }
                .font(.caption)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    scoreBar(label: String(localized: "llmfit.score.fit"), value: estimate.fitScore, color: tierColor)
                    scoreBar(label: String(localized: "llmfit.score.speed"), value: estimate.speedScore, color: .cyan)
                    scoreBar(label: String(localized: "llmfit.score.quality"), value: estimate.qualityScore, color: .purple)
                    scoreBar(label: String(localized: "llmfit.score.context"), value: estimate.contextScore, color: .indigo)
                }

                if estimate.isCalibrated {
                    Text(String(localized: "llmfit.calibrated_note"))
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
            .padding(14)
            .frame(width: 290)
        }
    }

    private func scoreBar(label: String, value: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            ProgressView(value: min(max(value, 0), 100), total: 100)
                .tint(color)
            Text(String(format: "%.0f", value))
                .font(.caption2)
                .monospacedDigit()
                .frame(width: 26, alignment: .trailing)
        }
    }
}
