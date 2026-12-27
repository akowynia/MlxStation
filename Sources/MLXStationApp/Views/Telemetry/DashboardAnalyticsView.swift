import SwiftUI
import Charts
import MLXCore

public struct DashboardAnalyticsView: View {
    @Bindable var environment: AppEnvironment

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "telemetry.title"))
                            .font(.title2)
                            .fontWeight(.bold)
                        if let model = environment.activeModel {
                            Text("Active Model: \(model)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No model currently loaded in Unified Memory")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button {
                        Task {
                            await environment.refreshUsage()
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }

                // Memory and TPS row
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    UnifiedMemoryGaugeView(
                        metrics: environment.systemMetrics,
                        activeModelName: environment.activeModel,
                        hardwareMemory: environment.hardwareTelemetry?.memory
                    )

                    TPSHistoryChart(
                        history: environment.tpsHistory,
                        currentTPS: environment.liveGenerationTPS,
                        lastTTFT: environment.lastTTFT
                    )
                }

                FluidTopHardwareView(
                    snapshot: environment.hardwareTelemetry,
                    history: environment.hardwareTelemetryHistory,
                    refreshIntervalSeconds: Binding(
                        get: { environment.telemetryRefreshIntervalSeconds },
                        set: { environment.setTelemetryRefreshInterval($0) }
                    )
                )

                // Model Usage Bar Chart
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "telemetry.models.title"))
                        .font(.headline)

                    if environment.modelUsage.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(String(localized: "telemetry.empty"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 140)
                    } else {
                        Chart(environment.modelUsage, id: \.modelId) { usage in
                            BarMark(
                                x: .value("Model", usage.modelId.split(separator: "/").last.map(String.init) ?? usage.modelId),
                                y: .value("Tokens", usage.totalTokens > 0 ? usage.totalTokens : usage.requestCount)
                            )
                            .foregroundStyle(by: .value("Model", usage.modelId.split(separator: "/").last.map(String.init) ?? usage.modelId))
                            .cornerRadius(4)
                        }
                        .chartLegend(.visible)
                        .frame(height: 200)
                    }
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
            }
            .padding(20)
        }
        .task {
            await environment.refreshUsage()
        }
    }
}
