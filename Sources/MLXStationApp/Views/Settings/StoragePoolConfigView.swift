import SwiftUI
import AppKit
import MLXCore

public struct StoragePoolConfigView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var selectedPath: String = ""
    @UIState private var volumeAlias: String = ""
    @UIState private var isDefault: Bool = false
    @UIState private var errorMessage: String?
    @UIState private var isAdding: Bool = false

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "settings.storage.title"))
                .font(.headline)

            // Add new volume bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Storage path...", text: $selectedPath)
                        .textFieldStyle(.roundedBorder)

                    Button(String(localized: "settings.storage.browse")) {
                        browseDirectory()
                    }
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 8) {
                    TextField("Alias (e.g. NVMe Expansion)", text: $volumeAlias)
                        .textFieldStyle(.roundedBorder)

                    Toggle(String(localized: "settings.storage.default"), isOn: $isDefault)
                        .toggleStyle(.checkbox)

                    Button(String(localized: "settings.storage.add")) {
                        addVolume()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedPath.isEmpty || volumeAlias.isEmpty || isAdding)
                }

                if let error = errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

            Divider()

            // List of volumes
            VStack(spacing: 10) {
                ForEach(environment.storageState.volumes) { volume in
                    volumeRow(volume)
                }
            }
        }
    }

    @ViewBuilder
    private func volumeRow(_ volume: StorageVolume) -> some View {
        let isAvailable = environment.storageState.isVolumeAvailable(id: volume.id)
        let usedBytes = volume.totalSpaceBytes > volume.freeSpaceBytes ? volume.totalSpaceBytes - volume.freeSpaceBytes : 0
        let fraction = volume.totalSpaceBytes > 0 ? Double(usedBytes) / Double(volume.totalSpaceBytes) : 0.0

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(volume.alias)
                            .font(.subheadline)
                            .fontWeight(.medium)

                        if volume.isDefault {
                            Text(String(localized: "settings.storage.default"))
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.18), in: Capsule())
                                .foregroundStyle(.blue)
                        }

                        if !isAvailable {
                            Text(String(localized: "settings.storage.disconnected"))
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.red.opacity(0.18), in: Capsule())
                                .foregroundStyle(.red)
                        }
                    }

                    Text(volume.path.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(formatBytes(volume.freeSpaceBytes)) free")
                        .font(.caption)
                        .fontWeight(.medium)
                    Text("Total: \(formatBytes(volume.totalSpaceBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(fraction > 0.9 ? .red : (fraction > 0.75 ? .orange : .blue))
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
    }

    private func browseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Storage Directory"

        if panel.runModal() == .OK, let url = panel.url {
            selectedPath = url.path
            if volumeAlias.isEmpty {
                volumeAlias = url.lastPathComponent
            }
        }
    }

    private func addVolume() {
        guard !selectedPath.isEmpty, !volumeAlias.isEmpty else { return }
        isAdding = true
        errorMessage = nil

        let url = URL(fileURLWithPath: selectedPath)
        Task {
            do {
                try await environment.registerStoragePool(path: url, alias: volumeAlias, isDefault: isDefault)
                await MainActor.run {
                    self.selectedPath = ""
                    self.volumeAlias = ""
                    self.isDefault = false
                    self.isAdding = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isAdding = false
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 GB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
