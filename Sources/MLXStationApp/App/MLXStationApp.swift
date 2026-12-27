import SwiftUI
import AppKit
import MLXServer

@main
public struct MLXStationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @UIState private var environment: AppEnvironment?

    public init() {
        self._environment = UIState(initialValue: nil)
    }

    public var body: some Scene {
        WindowGroup("MLX Station", id: "main-window") {
            Group {
                if let env = environment {
                    MainWindowView(environment: env)
                        .environment(\.locale, env.currentLocale)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Starting MLX Station...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 480, minHeight: 320)
                }
            }
            .task {
                if CommandLine.arguments.contains("--headless") {
                    return
                }
                if environment == nil {
                    let options = ServerStartupOptions.fromProcessInfo()
                    do {
                        let env = try await AppEnvironment.createDefault(
                            inMemory: false,
                            portOverride: options.portOverride,
                            exposeOverride: options.exposeOverride ? true : nil
                        )
                        if let warning = options.validationWarning {
                            env.logger.warning(warning, subsystem: "Server")
                        }
                        try await env.initEnvironment()
                        self.environment = env
                        appDelegate.environment = env
                        await MLXStationIntentRuntime.shared.register(daemon: env.daemon, engine: env.engine)
                        await MainActor.run {
                            QuickLauncherController.shared.configure(environment: env) {
                                NSApp.activate(ignoringOtherApps: true)
                            }
                            if env.quickLauncherEnabled {
                                QuickLauncherController.shared.registerHotkey()
                            }
                        }
                    } catch {
                        let fallbackEnv = try! await AppEnvironment.createDefault(
                            inMemory: true,
                            portOverride: options.portOverride,
                            exposeOverride: options.exposeOverride ? true : nil
                        )
                        try? await fallbackEnv.initEnvironment()
                        self.environment = fallbackEnv
                        appDelegate.environment = fallbackEnv
                    }
                }
            }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 640)

        MenuBarExtra {
            if let env = environment {
                MenuBarView(environment: env)
                    .environment(\.locale, env.currentLocale)
            } else {
                Text("MLX Station starting...")
            }
        } label: {
            Image(systemName: menuBarIconName)
        }
        .menuBarExtraStyle(.window)

        Settings {
            if let env = environment {
                SettingsView(environment: env)
                    .environment(\.locale, env.currentLocale)
            }
        }
    }

    private var menuBarIconName: String {
        guard let env = environment else { return "cpu" }
        if env.liveGenerationTPS > 0 {
            return "bolt.circle.fill"
        }
        if env.volumeWarningBanner != nil || env.serverState.lastErrorMessage != nil {
            return "exclamationmark.triangle.fill"
        }
        return "cpu"
    }
}
