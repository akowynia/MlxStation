import SwiftUI
import Charts

public struct TPSPoint: Identifiable {
    public let id: Int
    public let tps: Double
}

public struct TPSHistoryChart: View {
    let history: [Double]
    let currentTPS: Double
    let lastTTFT: Double?

    public init(history: [Double], currentTPS: Double, lastTTFT: Double?) {
        self.history = history
        self.currentTPS = currentTPS
        self.lastTTFT = lastTTFT
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "telemetry.tps.title"))
                    .font(.headline)
                Spacer()
                if let ttft = lastTTFT {
                    Text("TTFT: \(String(format: "%.0f ms", ttft))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                Text("\(String(format: "%.1f", currentTPS)) TPS")
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .monospacedDigit()
            }

            Chart(points) { point in
                LineMark(
                    x: .value("Step", point.id),
                    y: .value("TPS", point.tps)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(Color.accentColor)

                AreaMark(
                    x: .value("Step", point.id),
                    y: .value("TPS", point.tps)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.3), Color.accentColor.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .chartYAxis {
                AxisMarks(position: .leading)
            }
            .frame(height: 160)
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var points: [TPSPoint] {
        let displayList = history.suffix(40)
        return displayList.enumerated().map { index, val in
            TPSPoint(id: index, tps: val)
        }
    }
}
