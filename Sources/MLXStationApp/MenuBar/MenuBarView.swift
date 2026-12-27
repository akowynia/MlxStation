import SwiftUI
import AppKit

public struct MenuBarView: View {
    @Bindable var environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Status Header
            HStack(spacing: 8) {
                statusIndicator
                VStack(alignment: .leading, spacing: 2) {
                    Text("MLX Station")
                        .font(.headline)
                    if let activeModel = environment.activeModel {
                        Text(activeModel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(String(localized: "menu.status.idle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if environment.serverState.lastErrorMessage != nil {
                        Text(String(format: String(localized: "menu.server.error"), environment.serverState.port))
                            .font(.caption2)
                            .foregroundStyle(.red)
                    } else {
                        Text(environment.serverState.endpointDisplay)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let hw = environment.hardwareTelemetry {
                        let gpuText = hw.gpu.utilizationPercent.map { String(format: "GPU %.0f%%", $0) } ?? "GPU -"
                        let pkgText = hw.power.packageWatts.map { String(format: "%.1fW", $0) } ?? "-W"
                        Text(String(format: "CPU %.0f%% · %@ · %@ · %@", hw.cpu.overallPercent, gpuText, pkgText, hw.thermalLevel.rawValue.capitalized))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if !environment.loadedModelSlots.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "menu.loaded_models"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(environment.loadedModelSlots) { slot in
                        HStack(spacing: 6) {
                            if slot.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                            Text(slot.modelId.components(separatedBy: "/").last ?? slot.modelId)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            let gb = Double(slot.estimatedMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
                            Text(String(format: "%.1f GB · %ds", gb, slot.keepAliveRemainingSeconds()))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }

            // Main Menu Actions
            Button {
                QuickLauncherController.shared.togglePanel()
            } label: {
                Label(String(localized: "menu.quick_launcher"), systemImage: "sparkles")
            }
            .keyboardShortcut(" ", modifiers: [.command, .shift])
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            if let thermal = environment.thermalSnapshot, thermal.thermalLevel != .nominal {
                Label(
                    String(format: String(localized: "menu.thermal.warning"), thermal.thermalLevel.rawValue.capitalized),
                    systemImage: "thermometer.high"
                )
                .font(.caption)
                .foregroundStyle(thermal.thermalLevel == .critical ? .red : .orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main-window")
            } label: {
                Label(String(localized: "menu.open"), systemImage: "macwindow")
            }
            .keyboardShortcut("o", modifiers: .command)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Label(String(localized: "menu.settings"), systemImage: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            Divider()

            Button(role: .destructive) {
                Task {
                    await environment.shutdown()
                    NSApplication.shared.terminate(nil)
                }
            } label: {
                Label(String(localized: "menu.quit"), systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 260)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if environment.liveGenerationTPS > 0 {
            Circle()
                .fill(.green)
                .frame(width: 10, height: 10)
        } else if environment.serverState.lastErrorMessage != nil || environment.volumeWarningBanner != nil {
            Circle()
                .fill(.orange)
                .frame(width: 10, height: 10)
        } else {
            Circle()
                .fill(.blue)
                .frame(width: 10, height: 10)
        }
    }
}
