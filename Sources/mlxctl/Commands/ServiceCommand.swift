import Foundation
import ArgumentParser

public struct ServiceCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "service",
        abstract: "Manage the headless MLXStation LaunchAgent daemon.",
        subcommands: [
            ServiceInstallCommand.self,
            ServiceUninstallCommand.self,
            ServiceStatusCommand.self
        ],
        defaultSubcommand: ServiceStatusCommand.self
    )

    public init() {}
}

public struct ServiceInstallCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install and load the com.mlxstation.daemon LaunchAgent plist."
    )

    public static let defaultLabel = "com.mlxstation.daemon"

    @Option(name: .long, help: "Path to the MLXStation executable binary.")
    public var binary: String?

    @Option(name: .long, help: "HTTP server port for headless mode.")
    public var port: Int = 11434

    @Flag(name: .long, help: "Expose server to local network (requires API key auth).")
    public var expose: Bool = false

    public init() {}

    public static func defaultPlistURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(defaultLabel).plist")
    }

    public static func buildPlistData(executablePath: String, port: Int, expose: Bool) throws -> Data {
        guard !executablePath.isEmpty,
              !executablePath.contains("\0"),
              !executablePath.components(separatedBy: "/").contains("..") else {
            throw ValidationError("Invalid executable path.")
        }
        guard (1...65535).contains(port) else {
            throw ValidationError("Port must be between 1 and 65535.")
        }
        var args = [executablePath, "--headless", "--port", String(port)]
        if expose {
            args.append("--expose")
        }
        let dict: [String: Any] = [
            "Label": defaultLabel,
            "ProgramArguments": args,
            "RunAtLoad": true,
            "KeepAlive": true
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    public func run() async throws {
        let resolvedBinary: String
        if let binary, !binary.isEmpty {
            resolvedBinary = binary
        } else {
            let currentDir = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]).deletingLastPathComponent()
            resolvedBinary = currentDir.appendingPathComponent("MLXStation").path
        }

        let data = try Self.buildPlistData(executablePath: resolvedBinary, port: port, expose: expose)
        let plistURL = Self.defaultPlistURL()
        let dir = plistURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: plistURL, options: .atomic)

        let unloadProc = Process()
        unloadProc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        unloadProc.arguments = ["unload", plistURL.path]
        unloadProc.standardOutput = Pipe()
        unloadProc.standardError = Pipe()
        try? unloadProc.run()
        unloadProc.waitUntilExit()

        let loadProc = Process()
        loadProc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        loadProc.arguments = ["load", "-w", plistURL.path]
        try loadProc.run()
        loadProc.waitUntilExit()

        if loadProc.terminationStatus == 0 {
            print(ANSIColor.colorize("Installed and loaded LaunchAgent '\(Self.defaultLabel)'.", color: .green))
        } else {
            print(ANSIColor.colorize("Wrote LaunchAgent plist; launchctl returned exit code \(loadProc.terminationStatus).", color: .yellow))
        }
    }
}

public struct ServiceUninstallCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Unload and remove the com.mlxstation.daemon LaunchAgent plist."
    )

    public init() {}

    public func run() async throws {
        let plistURL = ServiceInstallCommand.defaultPlistURL()
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            print("LaunchAgent is not installed.")
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["unload", "-w", plistURL.path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()

        try FileManager.default.removeItem(at: plistURL)
        print(ANSIColor.colorize("Uninstalled LaunchAgent '\(ServiceInstallCommand.defaultLabel)'.", color: .green))
    }
}

public struct ServiceStatusCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Check installation and runtime status of the headless LaunchAgent."
    )

    public init() {}

    public func run() async throws {
        let plistURL = ServiceInstallCommand.defaultPlistURL()
        let installed = FileManager.default.fileExists(atPath: plistURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["list", ServiceInstallCommand.defaultLabel]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
        let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let loaded = (proc.terminationStatus == 0) && output.contains(ServiceInstallCommand.defaultLabel)

        print("Label:     \(ServiceInstallCommand.defaultLabel)")
        print("Installed: \(installed ? "yes" : "no")")
        print("Loaded:    \(loaded ? "yes" : "no")")
    }
}
