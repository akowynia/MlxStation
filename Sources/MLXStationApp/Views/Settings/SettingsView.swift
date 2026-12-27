import SwiftUI
import AppKit
import MLXCore
import MLXInference
import MLXServer

public struct SettingsView: View {
    @Bindable var environment: AppEnvironment
    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case integrations

        var id: String { rawValue }
    }

    @UIState private var selectedTab: SettingsTab = .general
    @UIState private var llmFitRefreshStatus: String? = nil
    @UIState private var hfTokenInput: String = ""
    @UIState private var securityStatusMessage: String? = nil
    @UIState private var corsOriginsDraft: String = ""
    @UIState private var isManagingVenv: Bool = false
    @UIState private var includeVLMInVenv: Bool = false
    @UIState private var includeAudioInVenv: Bool = false
    @UIState private var venvLogs: [String] = []
    @UIState private var venvErrorMessage: String? = nil
    @UIState private var venvTask: Task<Void, Never>? = nil
    @UIState private var mlxctlInstallStatus: String? = nil
    @UIState private var launchAgentStatusMessage: String? = nil
    @UIState private var clusterNodeHostInput: String = ""
    @UIState private var clusterNodeIPInput: String = ""
    @UIState private var clusterNodeMemInput: String = "32"
    @UIState private var clusterNodeUserInput: String = ""
    @UIState private var clusterErrorMessage: String? = nil
    @UIState private var serverPortInput: String = ""
    @UIState private var portStatusMessage: String? = nil
    @UIState private var portErrorMessage: String? = nil
    @UIState private var launchAgentNeedsReinstall: Bool = false

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Picker("", selection: $selectedTab) {
                    Text(String(localized: "settings.tab.general")).tag(SettingsTab.general)
                    Text(String(localized: "settings.tab.integrations")).tag(SettingsTab.integrations)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                if selectedTab == .integrations {
                    IntegrationsSettingsView(environment: environment)
                } else {
                // General Section
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "settings.general.title"))
                        .font(.title3)
                        .fontWeight(.semibold)

                    // Language Selector
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "settings.language.title"))
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(String(localized: "settings.language.desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { environment.currentLanguage },
                            set: { environment.setLanguage($0) }
                        )) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .frame(width: 140)
                    }

                    Divider()

                    Toggle(String(localized: "settings.general.auto_updates"), isOn: $environment.autoDownloadUpdates)
                        .toggleStyle(.switch)

                    HStack(spacing: 10) {
                        Button {
                            Task {
                                await environment.checkForUpdatesNow()
                            }
                        } label: {
                            if environment.isCheckingUpdates {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(String(localized: "settings.updates.check_btn"), systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(environment.isCheckingUpdates)

                        if let updateResult = environment.latestUpdateResult {
                            switch updateResult {
                            case .upToDate(let current):
                                Text(String(format: String(localized: "settings.updates.up_to_date"), current))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .updateAvailable(let info):
                                HStack(spacing: 6) {
                                    Text(String(format: String(localized: "settings.updates.available_format"), info.version))
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                    Link(String(localized: "settings.updates.open_release"), destination: info.htmlURL)
                                        .font(.caption)
                                }
                            }
                        }

                        Spacer()

                        Button(String(localized: "settings.cli.install_btn")) {
                            do {
                                let res = try MLXCTLInstaller.installToLocalBin()
                                if res.isLocalBinInPATH {
                                    mlxctlInstallStatus = String(format: String(localized: "settings.cli.installed_ok"), res.linkURL.path)
                                } else {
                                    mlxctlInstallStatus = String(format: String(localized: "settings.cli.installed_path_hint"), res.linkURL.path)
                                }
                            } catch {
                                mlxctlInstallStatus = error.localizedDescription
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let cliStatus = mlxctlInstallStatus {
                        Text(cliStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(String(localized: "settings.general.expose_network"), isOn: Binding(
                        get: { environment.serverState.isExposedToNetwork },
                        set: { newValue in
                            Task {
                                await environment.setExposedToNetwork(newValue)
                                await MainActor.run {
                                    environment.refreshLaunchAgentStatus()
                                    if environment.launchAgentStatus?.isInstalled == true {
                                        launchAgentNeedsReinstall = true
                                    }
                                }
                            }
                        }
                    ))
                    .toggleStyle(.switch)

                    Divider()

                    // Server Port Configuration
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "settings.server.port.title"))
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text(String(localized: "settings.server.port.desc"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            serverStatusBadge
                        }

                        HStack(spacing: 8) {
                            TextField("11434", text: $serverPortInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                                .frame(width: 110)
                                .onAppear {
                                    if serverPortInput.isEmpty {
                                        serverPortInput = String(environment.serverState.port)
                                    }
                                    environment.refreshLaunchAgentStatus()
                                }
                                .onChange(of: environment.serverState.port) { _, newPort in
                                    serverPortInput = String(newPort)
                                }
                                .onSubmit {
                                    applyServerPort(rawInput: serverPortInput)
                                }

                            Button(String(localized: "settings.server.port.apply")) {
                                applyServerPort(rawInput: serverPortInput)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(environment.serverState.isRestarting)

                            Button(String(localized: "settings.server.port.reset")) {
                                serverPortInput = String(ServerConfiguration.defaultPort)
                                applyServerPort(rawInput: String(ServerConfiguration.defaultPort))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(
                                environment.serverState.isRestarting ||
                                (environment.serverState.port == ServerConfiguration.defaultPort &&
                                 environment.serverState.isRunning &&
                                 environment.serverState.lastErrorMessage == nil)
                            )

                            if environment.serverState.lastErrorMessage != nil {
                                Button(String(localized: "settings.server.retry_btn")) {
                                    Task {
                                        await environment.restartServer()
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(environment.serverState.isRestarting)
                            }
                        }

                        if let err = portErrorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        } else if let msg = portStatusMessage {
                            Text(msg)
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else if let serverErr = environment.serverState.lastErrorMessage {
                            Text(serverErr)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }

                    Divider()

                    // Quick Launcher
                    Toggle(String(localized: "settings.quick_launcher.toggle"), isOn: Binding(
                        get: { environment.quickLauncherEnabled },
                        set: { enabled in
                            environment.quickLauncherEnabled = enabled
                            if enabled {
                                QuickLauncherController.shared.registerHotkey()
                            } else {
                                QuickLauncherController.shared.unregisterHotkey()
                            }
                        }
                    ))
                    .toggleStyle(.switch)

                    Divider()

                    // Thermal & Power policy
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "settings.thermal.title"))
                            .font(.subheadline.weight(.semibold))
                        Toggle(String(localized: "settings.thermal.pause_throttling"), isOn: Binding(
                            get: { environment.pauseBackgroundOnThermal },
                            set: { val in
                                environment.pauseBackgroundOnThermal = val
                                Task { await environment.applyThermalPolicy() }
                            }
                        ))
                        .toggleStyle(.switch)
                        Toggle(String(localized: "settings.thermal.pause_battery"), isOn: Binding(
                            get: { environment.pauseBackgroundOnLowBattery },
                            set: { val in
                                environment.pauseBackgroundOnLowBattery = val
                                Task { await environment.applyThermalPolicy() }
                            }
                        ))
                        .toggleStyle(.switch)
                        Stepper(
                            String(format: String(localized: "settings.thermal.battery_threshold"), environment.lowBatteryThresholdPercent),
                            value: Binding(
                                get: { environment.lowBatteryThresholdPercent },
                                set: { val in
                                    environment.lowBatteryThresholdPercent = val
                                    Task { await environment.applyThermalPolicy() }
                                }
                            ),
                            in: 5...80,
                            step: 5
                        )
                    }

                    Divider()

                    // Headless LaunchAgent Daemon
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "settings.headless.title"))
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 8) {
                            Button(String(localized: "settings.headless.install")) {
                                do {
                                    try environment.installLaunchAgent()
                                    launchAgentNeedsReinstall = false
                                    launchAgentStatusMessage = String(localized: "settings.headless.installed")
                                } catch {
                                    launchAgentStatusMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(String(localized: "settings.headless.uninstall")) {
                                do {
                                    try environment.uninstallLaunchAgent()
                                    launchAgentStatusMessage = String(localized: "settings.headless.uninstalled")
                                } catch {
                                    launchAgentStatusMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(String(localized: "settings.headless.refresh")) {
                                environment.refreshLaunchAgentStatus()
                                if let s = environment.launchAgentStatus {
                                    launchAgentStatusMessage = s.isLoaded
                                        ? String(localized: "settings.headless.status_running")
                                        : (s.isInstalled ? String(localized: "settings.headless.status_installed") : String(localized: "settings.headless.status_absent"))
                                }
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                        }
                        if let msg = launchAgentStatusMessage {
                            Text(msg)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if launchAgentNeedsReinstall {
                            Text(String(localized: "settings.headless.port_changed_hint"))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    Divider()

                    // Multi-Model Residency & Continuous Batching
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "settings.scaling.title"))
                            .font(.subheadline.weight(.semibold))
                        Stepper(
                            String(format: String(localized: "settings.scaling.max_models"), environment.maxConcurrentModels),
                            value: Binding(
                                get: { environment.maxConcurrentModels },
                                set: { val in
                                    environment.maxConcurrentModels = val
                                    Task { await environment.updateConcurrencySettings() }
                                }
                            ),
                            in: 1...8
                        )
                        Stepper(
                            String(format: String(localized: "settings.scaling.max_requests"), environment.maxConcurrentRequests),
                            value: Binding(
                                get: { environment.maxConcurrentRequests },
                                set: { val in
                                    environment.maxConcurrentRequests = val
                                    Task { await environment.updateConcurrencySettings() }
                                }
                            ),
                            in: 1...16
                        )
                    }

                    Divider()

                    // Distributed Cluster (mlx.distributed)
                    VStack(alignment: .leading, spacing: 8) {
                        let totalGB = Double(environment.clusterConfig.totalClusterMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
                        HStack {
                            Text(String(localized: "settings.cluster.title"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if !environment.clusterConfig.nodes.isEmpty {
                                Text(String(format: "%.0f GB Unified", totalGB))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Toggle(String(localized: "settings.cluster.enable"), isOn: Binding(
                            get: { environment.clusterConfig.isEnabled },
                            set: { val in
                                var cfg = environment.clusterConfig
                                cfg.isEnabled = val
                                Task {
                                    do {
                                        try await environment.saveClusterConfig(cfg)
                                        clusterErrorMessage = nil
                                    } catch {
                                        clusterErrorMessage = error.localizedDescription
                                    }
                                }
                            }
                        ))
                        .toggleStyle(.switch)

                        HStack(spacing: 10) {
                            Picker(String(localized: "settings.cluster.backend"), selection: Binding(
                                get: { environment.clusterConfig.backend },
                                set: { val in
                                    var cfg = environment.clusterConfig
                                    cfg.backend = val
                                    Task { try? await environment.saveClusterConfig(cfg) }
                                }
                            )) {
                                ForEach(DistributedBackend.allCases) { b in
                                    Text(b.rawValue.uppercased()).tag(b)
                                }
                            }
                            .frame(width: 170)

                            Picker(String(localized: "settings.cluster.transport"), selection: Binding(
                                get: { environment.clusterConfig.transport },
                                set: { val in
                                    var cfg = environment.clusterConfig
                                    cfg.transport = val
                                    Task { try? await environment.saveClusterConfig(cfg) }
                                }
                            )) {
                                ForEach(ClusterTransport.allCases) { t in
                                    Text(t.rawValue.capitalized).tag(t)
                                }
                            }
                            .frame(width: 190)
                        }

                        HStack(spacing: 6) {
                            TextField("hostname", text: $clusterNodeHostInput)
                                .textFieldStyle(.roundedBorder)
                            TextField("ip", text: $clusterNodeIPInput)
                                .textFieldStyle(.roundedBorder)
                            TextField("GB", text: $clusterNodeMemInput)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 56)
                            TextField("ssh user", text: $clusterNodeUserInput)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                            Button(String(localized: "settings.cluster.add_node")) {
                                let mem = Double(clusterNodeMemInput) ?? 32
                                let node = ClusterNodeConfig(
                                    hostname: clusterNodeHostInput.trimmingCharacters(in: .whitespacesAndNewlines),
                                    ipAddress: clusterNodeIPInput.trimmingCharacters(in: .whitespacesAndNewlines),
                                    memoryGB: mem,
                                    isLocal: environment.clusterConfig.nodes.isEmpty,
                                    sshUser: clusterNodeUserInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : clusterNodeUserInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                var cfg = environment.clusterConfig
                                cfg.nodes.append(node)
                                Task {
                                    do {
                                        try await environment.saveClusterConfig(cfg)
                                        clusterNodeHostInput = ""
                                        clusterNodeIPInput = ""
                                        clusterErrorMessage = nil
                                    } catch {
                                        clusterErrorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        ForEach(environment.clusterConfig.nodes) { node in
                            HStack {
                                Text("\(node.hostname) (\(node.ipAddress)) · \(Int(node.memoryGB)) GB")
                                    .font(.caption)
                                if let reach = environment.clusterReachability[node.id] {
                                    Text(reach)
                                        .font(.caption2)
                                        .foregroundStyle(reach.hasPrefix("OK") ? .green : .orange)
                                }
                                Spacer()
                                Button {
                                    var cfg = environment.clusterConfig
                                    cfg.nodes.removeAll { $0.id == node.id }
                                    Task { try? await environment.saveClusterConfig(cfg) }
                                } label: {
                                    Image(systemName: "trash").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        if !environment.clusterConfig.nodes.isEmpty {
                            Button(String(localized: "settings.cluster.verify_ssh")) {
                                Task { await environment.verifyClusterNodes() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let err = clusterErrorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Security & Privacy Section
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "settings.security.title"))
                        .font(.title3)
                        .fontWeight(.semibold)

                    Toggle(String(localized: "settings.security.require_auth_localhost"), isOn: Binding(
                        get: { environment.requireAuthOnLocalhost },
                        set: { newVal in
                            Task { await environment.setRequireAuthOnLocalhost(newVal) }
                        }
                    ))
                    .toggleStyle(.switch)

                    if environment.serverState.isExposedToNetwork {
                        Text(String(localized: "settings.security.network_auth_enforced"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    // API Keys
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "settings.security.admin_key"))
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text(environment.adminApiKeyPreview ?? String(localized: "settings.security.not_generated"))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if environment.adminApiKeyPreview != nil {
                                Button(String(localized: "chat.markdown.copy")) {
                                    Task {
                                        if let key = await environment.getAPIKey(isAdmin: true) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(key, forType: .string)
                                            securityStatusMessage = String(localized: "settings.security.key_copied")
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button(String(localized: "settings.security.rotate_btn")) {
                                Task {
                                    _ = try? await environment.generateOrRotateAPIKey(isAdmin: true)
                                    securityStatusMessage = String(localized: "settings.security.key_rotated")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "settings.security.inference_key"))
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text(environment.inferenceApiKeyPreview ?? String(localized: "settings.security.not_generated"))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if environment.inferenceApiKeyPreview != nil {
                                Button(String(localized: "chat.markdown.copy")) {
                                    Task {
                                        if let key = await environment.getAPIKey(isAdmin: false) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(key, forType: .string)
                                            securityStatusMessage = String(localized: "settings.security.key_copied")
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button(String(localized: "settings.security.rotate_btn")) {
                                Task {
                                    _ = try? await environment.generateOrRotateAPIKey(isAdmin: false)
                                    securityStatusMessage = String(localized: "settings.security.key_rotated")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    // Allowed CORS origins
                    HStack(spacing: 8) {
                        TextField(String(localized: "settings.security.cors_placeholder"), text: $corsOriginsDraft)
                            .textFieldStyle(.roundedBorder)
                            .onAppear {
                                if corsOriginsDraft.isEmpty && !environment.allowedCORSOrigins.isEmpty {
                                    corsOriginsDraft = environment.allowedCORSOrigins
                                }
                            }
                        Button(String(localized: "settings.security.save_btn")) {
                            Task {
                                await environment.setAllowedCORSOrigins(corsOriginsDraft)
                                securityStatusMessage = String(localized: "settings.security.cors_saved")
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    // Hugging Face Token
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(String(localized: "settings.security.hf_token"))
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Spacer()
                            Text(environment.hfTokenConfigured ? String(localized: "settings.security.configured") : String(localized: "settings.security.not_configured"))
                                .font(.caption)
                                .foregroundStyle(environment.hfTokenConfigured ? .green : .secondary)
                        }
                        HStack(spacing: 8) {
                            SecureField("hf_...", text: $hfTokenInput)
                                .textFieldStyle(.roundedBorder)
                            Button(String(localized: "settings.security.save_btn")) {
                                let token = hfTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !token.isEmpty else { return }
                                Task {
                                    try? await environment.saveHuggingFaceToken(token)
                                    await MainActor.run {
                                        hfTokenInput = ""
                                        securityStatusMessage = String(localized: "settings.security.hf_saved")
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(hfTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if environment.hfTokenConfigured {
                                Button(String(localized: "settings.security.clear_btn"), role: .destructive) {
                                    Task {
                                        try? await environment.clearHuggingFaceToken()
                                        await MainActor.run {
                                            securityStatusMessage = String(localized: "settings.security.hf_cleared")
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    Divider()

                    Toggle(String(localized: "settings.security.privacy_mode"), isOn: Binding(
                        get: { environment.privacyModeEnabled },
                        set: { environment.setPrivacyModeEnabled($0) }
                    ))
                    .toggleStyle(.switch)

                    HStack {
                        Text(String(localized: "settings.security.retention"))
                            .font(.subheadline)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { environment.retentionDays },
                            set: { environment.setRetentionDays($0) }
                        )) {
                            Text(String(localized: "settings.security.retention.forever")).tag(0)
                            Text("7d").tag(7)
                            Text("30d").tag(30)
                            Text("90d").tag(90)
                        }
                        .frame(width: 140)

                        Button(String(localized: "settings.security.prune_now")) {
                            Task {
                                let count = await environment.pruneHistoryNow()
                                securityStatusMessage = String(format: String(localized: "settings.security.pruned_count"), count)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let msg = securityStatusMessage {
                        Text(msg)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Python MLX Environment Section
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "settings.python.title"))
                        .font(.title3)
                        .fontWeight(.semibold)

                    Text(String(localized: "settings.python.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let info = environment.pythonEnvironmentInfo {
                        HStack(spacing: 10) {
                            Image(systemName: info.hasMLX ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(info.hasMLX ? .green : .orange)
                                .font(.title3)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.executableURL.path)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if info.hasMLX {
                                    Text(String(format: String(localized: "settings.python.mlx_ready"), info.pythonVersion ?? "3.x", info.mlxVersion ?? "detected"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(String(localized: "settings.python.missing_mlx_hint"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(String(localized: "settings.python.detecting"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        TextField(
                            String(localized: "settings.python.custom_placeholder"),
                            text: Binding(
                                get: { environment.customPythonPath },
                                set: { environment.setCustomPythonPath($0) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)

                        Button(String(localized: "settings.python.browse")) {
                            chooseCustomPython()
                        }

                        if !environment.customPythonPath.isEmpty {
                            Button(String(localized: "settings.python.reset")) {
                                environment.setCustomPythonPath("")
                            }
                        }
                    }

                    Divider()

                    // Managed App Venv (.mlx-station/venv)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "settings.python.venv.title"))
                                    .font(.subheadline.weight(.medium))
                                if let status = environment.venvStatus, status.exists {
                                    Text("Python \(status.pythonVersion ?? "?") • mlx-lm \(status.mlxLMVersion ?? "-") • mlx-vlm \(status.mlxVLMVersion ?? "-") • mlx-audio \(status.mlxAudioVersion ?? "-")")
                                        .font(.caption2)
                                        .foregroundStyle(status.isReady ? .green : .orange)
                                } else {
                                    Text(String(localized: "settings.python.venv.not_installed"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Toggle(String(localized: "settings.python.venv.include_vlm"), isOn: $includeVLMInVenv)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .disabled(isManagingVenv)
                                Toggle(String(localized: "settings.python.venv.include_audio"), isOn: $includeAudioInVenv)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .disabled(isManagingVenv)
                            }
                        }

                        HStack(spacing: 8) {
                            Button(String(localized: "settings.python.venv.install_btn")) {
                                runManagedVenvAction(upgradeOnly: false)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isManagingVenv)

                            Button(String(localized: "settings.python.venv.upgrade_btn")) {
                                runManagedVenvAction(upgradeOnly: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isManagingVenv || !(environment.venvStatus?.exists ?? false))

                            if isManagingVenv {
                                ProgressView().controlSize(.small)
                                Button(String(localized: "general.cancel"), role: .destructive) {
                                    venvTask?.cancel()
                                    Task { await environment.pythonVenvManager.cancel() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if let err = venvErrorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }

                        if !venvLogs.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(venvLogs.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(.caption2, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                            }
                            .frame(height: 110)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Storage Pools Section
                VStack(alignment: .leading, spacing: 14) {
                    StoragePoolConfigView(environment: environment)
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Context Length Section
                VStack(alignment: .leading, spacing: 14) {
                    ContextLengthSliderView(selectedTokens: $environment.selectedContextLength)
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Hardware & llmfit Estimation Section
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "settings.llmfit.title"))
                                .font(.title3)
                                .fontWeight(.semibold)
                            Text(String(localized: "settings.llmfit.desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task {
                                do {
                                    try await environment.refreshLLMFitCatalog()
                                    await MainActor.run {
                                        llmFitRefreshStatus = String(format: String(localized: "settings.llmfit.refreshed"), environment.llmFitCatalogCount)
                                    }
                                } catch {
                                    await MainActor.run {
                                        llmFitRefreshStatus = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            if environment.isRefreshingLLMFit {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(String(localized: "settings.llmfit.refresh_btn"), systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(environment.isRefreshingLLMFit)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(environment.hardwareProfile.chipName)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(String(format: "%.0f GB RAM • ~%.0f GB/s", environment.hardwareProfile.totalMemoryGB, environment.hardwareProfile.estimatedMemoryBandwidthGBs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            Text(String(format: String(localized: "settings.llmfit.cores"), environment.hardwareProfile.performanceCores, environment.hardwareProfile.efficiencyCores))
                            Text("•")
                            Text(String(format: String(localized: "settings.llmfit.catalog_count"), environment.llmFitCatalogCount))
                            if let updated = environment.llmFitLastUpdated {
                                Text("•")
                                Text(updated, format: .dateTime.month().day().hour().minute())
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    if let status = llmFitRefreshStatus {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )

                // Keep-Alive Section
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(localized: "settings.keepalive.title"))
                        .font(.headline)

                    Picker("", selection: Binding(
                        get: { environment.keepAliveDuration },
                        set: { environment.updateKeepAlive(duration: $0) }
                    )) {
                        Text(String(localized: "settings.keepalive.1m")).tag(TimeInterval(60))
                        Text(String(localized: "settings.keepalive.5m")).tag(TimeInterval(300))
                        Text(String(localized: "settings.keepalive.15m")).tag(TimeInterval(900))
                        Text(String(localized: "settings.keepalive.never")).tag(TimeInterval(0))
                    }
                    .pickerStyle(.radioGroup)
                }
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
                }
            }
            .padding(20)
        }
        .frame(minWidth: 500)
    }

    @ViewBuilder
    private var serverStatusBadge: some View {
        if environment.serverState.isRestarting {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(String(localized: "settings.server.status.restarting"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if environment.serverState.lastErrorMessage != nil {
            Label(String(format: String(localized: "menu.server.error"), environment.serverState.port), systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        } else if environment.serverState.isRunning {
            HStack(spacing: 6) {
                Circle()
                    .fill(.green)
                    .frame(width: 8, height: 8)
                Text(String(format: String(localized: "settings.server.status.running"), environment.serverState.endpointDisplay))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 6) {
                Circle()
                    .fill(.secondary)
                    .frame(width: 8, height: 8)
                Text(String(localized: "settings.server.status.stopped"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func applyServerPort(rawInput: String) {
        portErrorMessage = nil
        portStatusMessage = nil

        switch ServerConfiguration.validatePort(rawInput, allowPrivileged: false) {
        case .failure(.empty):
            portErrorMessage = String(localized: "settings.server.port.error.empty")
            return
        case .failure(.invalidFormat):
            portErrorMessage = String(localized: "settings.server.port.error.format")
            return
        case .failure(.outOfRange(let minPort, let maxPort)):
            portErrorMessage = String(format: String(localized: "settings.server.port.error.range"), minPort, maxPort)
            return
        case .success(let validPort):
            let previousPort = environment.serverState.port
            Task {
                do {
                    try await environment.setServerPort(validPort)
                    await MainActor.run {
                        serverPortInput = String(validPort)
                        portStatusMessage = String(format: String(localized: "settings.server.port.applied"), validPort)
                        environment.refreshLaunchAgentStatus()
                        if previousPort != validPort && environment.launchAgentStatus?.isInstalled == true {
                            launchAgentNeedsReinstall = true
                        }
                    }
                } catch {
                    await MainActor.run {
                        portErrorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func chooseCustomPython() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "common.choose")
        if panel.runModal() == .OK, let url = panel.url {
            environment.setCustomPythonPath(url.path)
        }
    }

    private func runManagedVenvAction(upgradeOnly: Bool) {
        isManagingVenv = true
        venvErrorMessage = nil
        venvLogs = []

        venvTask = Task {
            let stream = upgradeOnly
                ? environment.pythonVenvManager.upgradePackages(includeVLM: includeVLMInVenv, includeAudio: includeAudioInVenv)
                : environment.pythonVenvManager.createOrRepairVenv(includeVLM: includeVLMInVenv, includeAudio: includeAudioInVenv)
            do {
                for try await line in stream {
                    await MainActor.run {
                        venvLogs.append(line)
                        if venvLogs.count > 250 {
                            venvLogs.removeFirst(venvLogs.count - 250)
                        }
                    }
                }
                let venvPython = PythonVenvManager.pythonBinary(in: PythonVenvManager.defaultVenvDirectory()).path
                await MainActor.run {
                    if environment.customPythonPath.isEmpty {
                        environment.setCustomPythonPath(venvPython)
                    }
                }
                await environment.refreshManagedVenvStatus()
                await environment.refreshPythonEnvironment()
                await MainActor.run {
                    isManagingVenv = false
                }
            } catch {
                await MainActor.run {
                    isManagingVenv = false
                    venvErrorMessage = error.localizedDescription
                }
            }
        }
    }
}
