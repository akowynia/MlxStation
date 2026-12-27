import SwiftUI
import MLXHub
import MLXCore
import MLXInference

public struct ModelCardView: View {
    let card: HFModelCard
    let isInstalled: Bool
    let downloadProgress: DownloadProgress?
    let volumes: [StorageVolume]
    let llmFitEstimate: LLMFitEstimate?
    let viewMode: ExplorerViewMode
    let onDownload: (UUID?) -> Void
    let onShowDetails: () -> Void

    @UIState private var selectedVolumeId: UUID?

    public init(
        card: HFModelCard,
        isInstalled: Bool,
        downloadProgress: DownloadProgress?,
        volumes: [StorageVolume],
        llmFitEstimate: LLMFitEstimate? = nil,
        viewMode: ExplorerViewMode = .cards,
        onDownload: @escaping (UUID?) -> Void,
        onShowDetails: @escaping () -> Void = {}
    ) {
        self.card = card
        self.isInstalled = isInstalled
        self.downloadProgress = downloadProgress
        self.volumes = volumes
        self.llmFitEstimate = llmFitEstimate
        self.viewMode = viewMode
        self.onDownload = onDownload
        self.onShowDetails = onShowDetails
        self._selectedVolumeId = UIState(initialValue: volumes.first(where: { $0.isDefault })?.id ?? volumes.first?.id)
    }

    private var recommendedEngineLabel: String {
        let compat = ModelCompatibilityDetector.detectFromModelId(card.id)
        return compat.recommendedEngine == .nativeSwift ? "Swift MLX" : "Python MLX"
    }

    public var body: some View {
        switch viewMode {
        case .cards:
            fullCardBody
        case .grid:
            gridCardBody
        case .compact:
            compactRowBody
        }
    }

    private var fullCardBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: onShowDetails) {
                        Text(card.id)
                            .font(.headline)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 10) {
                        if let author = card.author {
                            Label(author, systemImage: "person.circle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Label(formatCount(card.downloads), systemImage: "arrow.down.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Label(formatCount(card.likes), systemImage: "heart")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Label(sizeLabel, systemImage: "internaldrive")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let params = card.estimatedParameterCountBillions {
                            Text(String(format: "%.1fB", params))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    if card.isGated {
                        Label(String(localized: "explorer.card.gated"), systemImage: "lock.fill")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                    }

                    if isInstalled {
                        Text(String(localized: "explorer.card.installed"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.2), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
            }

            // Badges row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let est = llmFitEstimate {
                        LLMFitBadgeView(estimate: est, compact: true)
                    }
                    badgePill(
                        text: String(localized: String.LocalizationValue(card.primaryCategory.titleKey)),
                        systemImage: card.primaryCategory.systemImage,
                        tint: .blue
                    )
                    if let quant = card.quantization {
                        badgePill(text: quant.uppercased(), tint: .purple)
                    }
                    badgePill(text: recommendedEngineLabel, tint: .secondary)
                    ForEach(card.tags.prefix(3), id: \.self) { tag in
                        Text(tag)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            actionRow(showVolumePicker: true)
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var gridCardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Button(action: onShowDetails) {
                        Text(card.modelName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)

                    Text(card.author ?? "")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if card.isGated {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if isInstalled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 5) {
                if let est = llmFitEstimate {
                    LLMFitBadgeView(estimate: est, compact: true)
                }
                if let quant = card.quantization {
                    badgePill(text: quant.uppercased(), tint: .purple)
                }
                badgePill(
                    text: String(localized: String.LocalizationValue(card.primaryCategory.titleKey)),
                    tint: .blue
                )
            }

            HStack(spacing: 8) {
                Label(formatCount(card.downloads), systemImage: "arrow.down")
                Label(formatCount(card.likes), systemImage: "heart")
                Spacer()
                Text(sizeLabel)
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            Divider()

            actionRow(showVolumePicker: false)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private var compactRowBody: some View {
        HStack(spacing: 10) {
            Button(action: onShowDetails) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(card.id)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if card.isGated {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(String(localized: String.LocalizationValue(card.primaryCategory.titleKey)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let quant = card.quantization {
                badgePill(text: quant.uppercased(), tint: .purple)
                    .frame(width: 60)
            } else {
                Text("-")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 60)
            }

            Text(sizeLabel)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .trailing)

            if let est = llmFitEstimate {
                LLMFitBadgeView(estimate: est, compact: true)
                    .frame(width: 84)
            } else {
                Spacer().frame(width: 84)
            }

            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                Text(formatCount(card.downloads))
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: 64, alignment: .trailing)

            if let progress = downloadProgress {
                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)
                    .frame(width: 86)
            } else if isInstalled {
                Text(String(localized: "explorer.card.installed"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.green)
                    .frame(width: 86, alignment: .trailing)
            } else {
                Button {
                    onDownload(selectedVolumeId)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .frame(width: 86, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func actionRow(showVolumePicker: Bool) -> some View {
        if let progress = downloadProgress {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)

                HStack {
                    Text(String(format: "%.1f%%", progress.fractionCompleted * 100))
                        .font(.caption2)
                        .monospacedDigit()
                    Spacer()
                    Text(String(format: "%.1f MB/s", progress.currentSpeedBytesPerSecond / (1024 * 1024)))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            HStack(spacing: 8) {
                if showVolumePicker && !isInstalled && volumes.count > 1 {
                    Picker("", selection: $selectedVolumeId) {
                        ForEach(volumes) { vol in
                            Text("\(vol.alias) (\(formatBytes(vol.freeSpaceBytes)))")
                                .tag(Optional(vol.id))
                        }
                    }
                    .frame(maxWidth: 200)
                }

                Spacer()

                Button(String(localized: "explorer.card.details")) {
                    onShowDetails()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !isInstalled {
                    Button {
                        onDownload(selectedVolumeId)
                    } label: {
                        Label(String(localized: "explorer.card.download"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private func badgePill(text: String, systemImage: String? = nil, tint: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
            }
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        .foregroundStyle(tint)
    }

    private var sizeLabel: String {
        let bytes = card.estimatedSizeBytes
        guard bytes > 0 else {
            return String(localized: "explorer.card.size_unknown")
        }
        let formatted = formatBytes(bytes)
        return card.isEstimatedSize ? "~\(formatted)" : formatted
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
