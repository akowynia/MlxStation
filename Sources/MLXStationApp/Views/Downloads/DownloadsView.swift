import SwiftUI
import MLXHub

public struct DownloadsView: View {
    @Bindable var environment: AppEnvironment

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Header
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "downloads.title"))
                        .font(.largeTitle)
                        .fontWeight(.bold)
                    Text(String(localized: "downloads.subtitle"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                // Active Downloads Section
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(String(localized: "downloads.active"), systemImage: "arrow.down.circle.fill")
                            .font(.headline)
                        Spacer()
                        if !environment.downloadQueue.isEmpty {
                            Text("\(environment.downloadQueue.count)")
                                .font(.caption)
                                .fontWeight(.bold)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(.blue.opacity(0.15), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }

                    if environment.downloadQueue.isEmpty {
                        HStack {
                            Spacer()
                            VStack(spacing: 8) {
                                Image(systemName: "tray")
                                    .font(.system(size: 32))
                                    .foregroundStyle(.tertiary)
                                Text(String(localized: "downloads.active.empty"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 24)
                            Spacer()
                        }
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        ForEach(environment.downloadQueue, id: \.modelId) { item in
                            activeDownloadCard(item)
                        }
                    }
                }

                Divider()

                // Download History & Model Frequency Section
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(String(localized: "downloads.history"), systemImage: "clock.arrow.circlepath")
                            .font(.headline)
                        Spacer()
                        if !environment.downloadState.history.isEmpty {
                            Button(role: .destructive) {
                                environment.downloadState.clearHistory()
                            } label: {
                                Label(String(localized: "downloads.clear"), systemImage: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }

                    if environment.downloadState.history.isEmpty {
                        HStack {
                            Spacer()
                            VStack(spacing: 8) {
                                Image(systemName: "clock")
                                    .font(.system(size: 32))
                                    .foregroundStyle(.tertiary)
                                Text(String(localized: "downloads.history.empty"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 24)
                            Spacer()
                        }
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(environment.downloadState.history) { historyItem in
                                historyRow(historyItem)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func activeDownloadCard(_ item: DownloadProgress) -> some View {
        let pct = item.totalBytes > 0 ? Double(item.downloadedBytes) / Double(item.totalBytes) : 0.0
        let downloadedMB = Double(item.downloadedBytes) / (1024.0 * 1024.0)
        let totalMB = Double(item.totalBytes) / (1024.0 * 1024.0)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.modelId)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button(role: .destructive) {
                    environment.cancelDownload(modelId: item.modelId)
                } label: {
                    Label(String(localized: "downloads.cancel"), systemImage: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            }

            ProgressView(value: pct, total: 1.0)
                .tint(.blue)

            HStack {
                Text(String(format: "%.1f / %.1f MB (%.1f%%)", downloadedMB, totalMB, pct * 100))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if item.currentSpeedBytesPerSecond > 0 {
                    Text(String(format: "%.1f MB/s", item.currentSpeedBytesPerSecond / (1024.0 * 1024.0)))
                        .font(.caption)
                        .fontWeight(.semibold)

                    let remainingBytes = max(item.totalBytes - item.downloadedBytes, 0)
                    let eta = Double(remainingBytes) / item.currentSpeedBytesPerSecond
                    Text(String(localized: "downloads.eta") + ": \(Int(eta))s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func historyRow(_ item: DownloadHistoryItem) -> some View {
        let count = environment.downloadState.downloadCount(for: item.modelId)
        HStack(spacing: 12) {
            statusIcon(for: item.status)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.modelId)
                    .font(.subheadline)
                    .fontWeight(.medium)
                HStack(spacing: 8) {
                    Text(item.date, style: .date)
                    Text(item.date, style: .time)
                    if item.totalBytes > 0 {
                        Text("•")
                        Text(String(format: "%.1f MB", Double(item.totalBytes) / (1024.0 * 1024.0)))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            // Download count pill
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.caption2)
                Text(String(localized: "downloads.count") + ": \(count)")
                    .font(.caption)
                    .fontWeight(.semibold)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12), in: Capsule())

            statusBadge(for: item.status)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func statusIcon(for status: DownloadHistoryStatus) -> some View {
        switch status {
        case .inProgress:
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 18))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 18))
        case .cancelled:
            Image(systemName: "slash.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 18))
        }
    }

    @ViewBuilder
    private func statusBadge(for status: DownloadHistoryStatus) -> some View {
        switch status {
        case .inProgress:
            Text(String(localized: "downloads.status.inprogress"))
                .font(.caption2)
                .fontWeight(.bold)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.blue.opacity(0.15), in: Capsule())
                .foregroundStyle(.blue)
        case .completed:
            Text(String(localized: "downloads.status.completed"))
                .font(.caption2)
                .fontWeight(.bold)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.green.opacity(0.15), in: Capsule())
                .foregroundStyle(.green)
        case .failed(let err):
            Text(err)
                .font(.caption2)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.red.opacity(0.15), in: Capsule())
                .foregroundStyle(.red)
        case .cancelled:
            Text(String(localized: "downloads.status.cancelled"))
                .font(.caption2)
                .fontWeight(.bold)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.orange.opacity(0.15), in: Capsule())
                .foregroundStyle(.orange)
        }
    }
}
