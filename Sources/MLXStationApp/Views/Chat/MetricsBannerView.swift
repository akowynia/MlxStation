import SwiftUI

public struct MetricsBannerView: View {
    let tps: Double
    let ttft: Double?
    let tokenCount: Int
    let modelName: String?

    public init(
        tps: Double,
        ttft: Double?,
        tokenCount: Int,
        modelName: String?
    ) {
        self.tps = tps
        self.ttft = ttft
        self.tokenCount = tokenCount
        self.modelName = modelName
    }

    public var body: some View {
        HStack(spacing: 16) {
            if let model = modelName {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .foregroundStyle(.tint)
                    Text(model)
                        .font(.caption)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
            }

            Spacer()

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text(String(localized: "chat.metrics.tps"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f", tps))
                        .font(.caption)
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }

                if let ttft = ttft {
                    HStack(spacing: 4) {
                        Text(String(localized: "chat.metrics.ttft"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.0f ms", ttft))
                            .font(.caption)
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    }
                }

                HStack(spacing: 4) {
                    Text(String(localized: "chat.metrics.tokens"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(tokenCount)")
                        .font(.caption)
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
        .overlay(
            Divider(), alignment: .bottom
        )
    }
}
