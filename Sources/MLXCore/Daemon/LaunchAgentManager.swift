import Foundation

public struct LaunchAgentConfig: Sendable, Equatable {
    public static let defaultLabel = "com.mlxstation.daemon"

    public let label: String
    public let executablePath: String
    public let port: Int
    public let exposeToNetwork: Bool
    public let standardOutPath: String?
    public let standardErrorPath: String?
    public let runAtLoad: Bool
    public let keepAlive: Bool

    public init(
        label: String = defaultLabel,
        executablePath: String,
        port: Int = 11434,
        exposeToNetwork: Bool = false,
        standardOutPath: String? = nil,
        standardErrorPath: String? = nil,
        runAtLoad: Bool = true,
        keepAlive: Bool = true
    ) {
        self.label = label
        self.executablePath = executablePath
        self.port = port
        self.exposeToNetwork = exposeToNetwork
        self.standardOutPath = standardOutPath
        self.standardErrorPath = standardErrorPath
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
    }
}

public struct LaunchAgentStatus: Sendable, Equatable {
    public let isInstalled: Bool
    public let isLoaded: Bool
    public let plistURL: URL

    public init(isInstalled: Bool, isLoaded: Bool, plistURL: URL) {
        self.isInstalled = isInstalled
        self.isLoaded = isLoaded
        self.plistURL = plistURL
    }
}

public enum LaunchAgentManager {
    public static func defaultPlistURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        label: String = LaunchAgentConfig.defaultLabel
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    public static func generatePlistData(config: LaunchAgentConfig) throws -> Data {
        let trimmedExec = config.executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExec.isEmpty,
              !trimmedExec.contains("\0"),
              !trimmedExec.components(separatedBy: "/").contains("..") else {
            throw MLXStationError.permissionDenied("Invalid executable path for LaunchAgent")
        }
        guard (1...65535).contains(config.port) else {
            throw MLXStationError.invalidState("Port must be between 1 and 65535")
        }
        guard !config.label.isEmpty, !config.label.contains("\0"), !config.label.contains("/") else {
            throw MLXStationError.permissionDenied("Invalid LaunchAgent label")
        }

        var args: [String] = [trimmedExec, "--headless", "--port", String(config.port)]
        if config.exposeToNetwork {
            args.append("--expose")
        }

        var dict: [String: Any] = [
            "Label": config.label,
            "ProgramArguments": args,
            "RunAtLoad": config.runAtLoad,
            "KeepAlive": config.keepAlive
        ]
        if let outPath = config.standardOutPath, !outPath.isEmpty, !outPath.contains("\0") {
            dict["StandardOutPath"] = outPath
        }
        if let errPath = config.standardErrorPath, !errPath.isEmpty, !errPath.contains("\0") {
            dict["StandardErrorPath"] = errPath
        }

        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    @discardableResult
    public static func validatePlistData(
        _ data: Data,
        expectedLabel: String = LaunchAgentConfig.defaultLabel
    ) throws -> [String: Any] {
        var format: PropertyListSerialization.PropertyListFormat = .xml
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        guard let dict = raw as? [String: Any] else {
            throw MLXStationError.invalidState("LaunchAgent plist root must be a dictionary")
        }
        guard let label = dict["Label"] as? String, label == expectedLabel else {
            throw MLXStationError.invalidState("LaunchAgent plist Label does not match '\(expectedLabel)'")
        }
        guard let args = dict["ProgramArguments"] as? [String],
              args.count >= 2,
              args.contains("--headless") else {
            throw MLXStationError.invalidState("LaunchAgent ProgramArguments must contain '--headless'")
        }
        guard dict["RunAtLoad"] is Bool, dict["KeepAlive"] is Bool else {
            throw MLXStationError.invalidState("LaunchAgent plist must include boolean RunAtLoad and KeepAlive keys")
        }
        return dict
    }

    @discardableResult
    public static func install(
        config: LaunchAgentConfig,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        loadImmediately: Bool = true
    ) throws -> URL {
        let data = try generatePlistData(config: config)
        _ = try validatePlistData(data, expectedLabel: config.label)

        let plistURL = defaultPlistURL(homeDirectory: homeDirectory, label: config.label)
        let agentsDir = plistURL.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: agentsDir.path) {
            try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        }
        try data.write(to: plistURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)

        if loadImmediately {
            _ = runLaunchctl(arguments: ["unload", plistURL.path])
            _ = runLaunchctl(arguments: ["load", "-w", plistURL.path])
        }
        return plistURL
    }

    public static func uninstall(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        label: String = LaunchAgentConfig.defaultLabel
    ) throws {
        let plistURL = defaultPlistURL(homeDirectory: homeDirectory, label: label)
        if FileManager.default.fileExists(atPath: plistURL.path) {
            _ = runLaunchctl(arguments: ["unload", "-w", plistURL.path])
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    public static func status(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        label: String = LaunchAgentConfig.defaultLabel
    ) -> LaunchAgentStatus {
        let plistURL = defaultPlistURL(homeDirectory: homeDirectory, label: label)
        let installed = FileManager.default.fileExists(atPath: plistURL.path)
        let (exitCode, output) = runLaunchctl(arguments: ["list", label])
        let loaded = (exitCode == 0) && output.contains(label)
        return LaunchAgentStatus(isInstalled: installed, isLoaded: loaded, plistURL: plistURL)
    }

    @discardableResult
    private static func runLaunchctl(arguments: [String]) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    }
}
