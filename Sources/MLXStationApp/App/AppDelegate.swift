import AppKit
import Foundation
import MLXServer

public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var environment: AppEnvironment?
    public var isHeadless: Bool {
        CommandLine.arguments.contains("--headless")
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if isHeadless {
            NSApp.setActivationPolicy(.accessory)
            for window in NSApp.windows {
                window.orderOut(nil)
            }
            Task { @MainActor in
                let options = ServerStartupOptions.fromProcessInfo()
                if let warning = options.validationWarning {
                    fputs("Warning: \(warning)\n", stderr)
                }
                if let env = try? await AppEnvironment.createDefault(
                    inMemory: false,
                    portOverride: options.portOverride,
                    exposeOverride: options.exposeOverride ? true : nil
                ) {
                    if let warning = options.validationWarning {
                        env.logger.warning(warning, subsystem: "Server")
                    }
                    try? await env.initEnvironment()
                    self.environment = env
                    await MLXStationIntentRuntime.shared.register(daemon: env.daemon, engine: env.engine)
                }
            }
        } else {
            NSApp.setActivationPolicy(.regular)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !isHeadless else { return false }
        if !flag {
            for window in sender.windows {
                window.makeKeyAndOrderFront(self)
            }
        }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        QuickLauncherController.shared.unregisterHotkey()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            if let env = self.environment {
                await env.shutdown()
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 3.0)
    }
}
