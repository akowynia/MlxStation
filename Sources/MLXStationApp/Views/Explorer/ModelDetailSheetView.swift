import SwiftUI
import AppKit
import MLXHub
import MLXCore
import MLXInference

public struct ModelDetailSheetView: View {
    let initialCard: HFModelCard
    @Bindable var environment: AppEnvironment
    let isInstalled: Bool
    let volumes: [StorageVolume]
    let onDownload: (HFModelCard, UUID?) -> Void

    @Environment(\.dismiss) private var dismiss
    @UIState private var detailedCard: HFModelCard?
    @UIState private var isLoadingDetails: Bool = true
    @UIState private var loadError: String?
    @UIState private var selectedVolumeId: UUID?

    public init(
        card: HFModelCard,
        environment: AppEnvironment,
        isInstalled: Bool,
        volumes: [StorageVolume],
        onDownload: @escaping (HFModelCard, UUID?) -> Void
    ) {
        self.initialCard = card
        self.environment = environment
        self.isInstalled = isInstalled
        self.volumes = volumes
        self.onDownload = onDownload
        self._selectedVolumeId = UIState(initialValue: volumes.first(where: { $0.isDefault })?.id ?? volumes.first?.id)
    }

    private var activeCard: HFModelCard {
        detailedCard ?? initialCard
    }

    private var fitEstimate: LLMFitEstimate {
        environment.estimateLLMFit(for: activeCard)
    }

    private var compatibility: ModelCompatibility {
        ModelCompatibilityDetector.detectFromModelId(activeCard.id)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(activeCard.id)
                        .font(.title3.weight(.bold))
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        if let author = activeCard.author {
                            Label(author, systemImage: "person.circle")
                        }
                        Label(String(localized: String.LocalizationValue(activeCard.primaryCategory.titleKey)), systemImage: activeCard.primaryCategory.systemImage)
                        if let quant = activeCard.quantization {
                            Text(quant.uppercased())
                                .fontWeight(.semibold)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(18)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Gated notice
                    if activeCard.isGated {
                        HStack(spacing: 10) {
                            Image(systemName: "lock.shield.fill")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "explorer.details.gated_title"))
                                    .font(.subheadline.weight(.semibold))
                                Text(environment.hfTokenConfigured
                                     ? String(localized: "explorer.details.gated_token_ok")
                                     : String(localized: "explorer.details.gated_token_missing"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // Key Metrics Grid
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 10) {
                        metricTile(
                            title: String(localized: "explorer.details.size"),
                            value: formattedSize(activeCard)
                        )
                        metricTile(
                            title: String(localized: "explorer.details.engine"),
                            value: compatibility.recommendedEngine == .nativeSwift ? "Native Swift MLX" : "Python MLX"
                        )
                        metricTile(
                            title: String(localized: "explorer.details.params"),
                            value: activeCard.estimatedParameterCountBillions.map { String(format: "%.1fB", $0) } ?? "-"
                        )
                        metricTile(
                            title: String(localized: "explorer.sort.downloads"),
                            value: "\(activeCard.downloads)"
                        )
                        metricTile(
                            title: String(localized: "explorer.sort.likes"),
                            value: "\(activeCard.likes)"
                        )
                        metricTile(
                            title: String(localized: "explorer.details.family"),
                            value: String(localized: String.LocalizationValue(activeCard.modelFamily.titleKey))
                        )
                    }

                    // Hardware fit
                    HStack {
                        LLMFitBadgeView(estimate: fitEstimate, compact: false)
                        Spacer()
                    }

                    // Files list
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(String(localized: "explorer.details.files"))
                                .font(.headline)
                            Spacer()
                            if isLoadingDetails {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }

                        if let err = loadError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if activeCard.siblings.isEmpty && !isLoadingDetails {
                            Text(String(localized: "explorer.details.no_files"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(activeCard.siblings, id: \.rfilename) { file in
                                    HStack {
                                        Text(file.rfilename)
                                            .font(.system(.caption, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(file.effectiveSize > 0 ? formatBytes(file.effectiveSize) : "-")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 8)
                                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }

                    if !activeCard.tags.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "explorer.details.tags"))
                                .font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(activeCard.tags, id: \.self) { tag in
                                        Text(tag)
                                            .font(.caption2)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(Color.secondary.opacity(0.12), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            // Footer
            HStack(spacing: 12) {
                if let url = activeCard.huggingfaceURL {
                    Button {
                        if url.scheme?.lowercased() == "https" && url.host?.lowercased() == "huggingface.co" {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label(String(localized: "explorer.details.open_hf"), systemImage: "safari")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if !isInstalled {
                    if volumes.count > 1 {
                        Picker("", selection: $selectedVolumeId) {
                            ForEach(volumes) { vol in
                                Text("\(vol.alias) (\(formatBytes(vol.freeSpaceBytes)))")
                                    .tag(Optional(vol.id))
                            }
                        }
                        .frame(width: 190)
                    }

                    Button {
                        onDownload(activeCard, selectedVolumeId)
                        dismiss()
                    } label: {
                        Label(String(localized: "explorer.card.download"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text(String(localized: "explorer.card.installed"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 560)
        .task {
            await loadDetails()
        }
    }

    private func loadDetails() async {
        isLoadingDetails = true
        loadError = nil
        do {
            let full = try await environment.hubClient.fetchModelDetails(modelId: initialCard.id)
            self.detailedCard = full
        } catch {
            self.loadError = error.localizedDescription
        }
        isLoadingDetails = false
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func formattedSize(_ card: HFModelCard) -> String {
        let bytes = card.estimatedSizeBytes
        guard bytes > 0 else { return String(localized: "explorer.card.size_unknown") }
        let formatted = formatBytes(bytes)
        return card.isEstimatedSize ? "~\(formatted)" : formatted
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
