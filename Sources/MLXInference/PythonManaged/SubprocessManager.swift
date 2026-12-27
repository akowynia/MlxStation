import Foundation
import MLXCore

public struct PythonEnvironmentInfo: Sendable, Equatable {
    public let executableURL: URL
    public let hasMLX: Bool
    public let pythonVersion: String?
    public let mlxVersion: String?

    public init(
        executableURL: URL,
        hasMLX: Bool,
        pythonVersion: String?,
        mlxVersion: String?
    ) {
        self.executableURL = executableURL
        self.hasMLX = hasMLX
        self.pythonVersion = pythonVersion
        self.mlxVersion = mlxVersion
    }
}

private final class PythonPathCache: @unchecked Sendable {
    static let shared = PythonPathCache()
    private let lock = NSLock()
    private var cachedURL: URL?
    private var cachedInfo: PythonEnvironmentInfo?

    func getURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return cachedURL
    }

    func setURL(_ url: URL?) {
        lock.lock()
        defer { lock.unlock() }
        cachedURL = url
    }

    func getInfo() -> PythonEnvironmentInfo? {
        lock.lock()
        defer { lock.unlock() }
        return cachedInfo
    }

    func setInfo(_ info: PythonEnvironmentInfo?) {
        lock.lock()
        defer { lock.unlock() }
        cachedInfo = info
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        cachedURL = nil
        cachedInfo = nil
    }
}

public actor SubprocessManager {
    private var process: Process?
    private var socketURL: URL?
    private var hostfileURL: URL?
    private var clusterConfig: ClusterConfig?
    private let customPythonURL: URL?
    private let runnerScriptURL: URL?
    private var terminationHandler: (@Sendable (Int32) -> Void)?

    public init(customPythonURL: URL? = nil, runnerScriptURL: URL? = nil, clusterConfig: ClusterConfig? = nil) {
        self.customPythonURL = customPythonURL
        self.runnerScriptURL = runnerScriptURL
        self.clusterConfig = clusterConfig
    }

    public func setClusterConfig(_ config: ClusterConfig?) {
        self.clusterConfig = config
    }

    public var isRunning: Bool {
        process?.isRunning ?? false
    }

    public var currentSocketPath: String? {
        socketURL?.path
    }

    public func setTerminationHandler(_ handler: @Sendable @escaping (Int32) -> Void) {
        self.terminationHandler = handler
    }

    public func start() async throws -> String {
        if let proc = process, proc.isRunning, let sock = socketURL {
            return sock.path
        }

        let pythonExecutable = try resolvePythonExecutable()
        let runnerScript = try resolveRunnerScript()

        let tempDir = FileManager.default.temporaryDirectory
        let socketName = "mlx_station_\(UUID().uuidString).sock"
        let sockURL = tempDir.appendingPathComponent(socketName)
        self.socketURL = sockURL

        if FileManager.default.fileExists(atPath: sockURL.path) {
            try? FileManager.default.removeItem(at: sockURL)
        }

        let proc = Process()
        proc.executableURL = pythonExecutable
        if let cluster = clusterConfig, cluster.isEnabled, cluster.nodes.count >= 2 {
            let hfData = try cluster.generateHostfileJSON()
            let hfURL = tempDir.appendingPathComponent("mlx_hostfile_\(UUID().uuidString).json")
            try hfData.write(to: hfURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: hfURL.path)
            self.hostfileURL = hfURL
            proc.arguments = try cluster.buildMLXLaunchArguments(
                hostfilePath: hfURL.path,
                runnerScriptPath: runnerScript.path,
                socketPath: sockURL.path
            )
        } else {
            proc.arguments = [runnerScript.path, "--socket", sockURL.path]
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        proc.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            Task { [weak self] in
                await self?.handleProcessTerminated(status: status)
            }
        }

        do {
            try proc.run()
            self.process = proc
        } catch {
            cleanupSocket()
            throw MLXStationError.subprocessFailed("Failed to launch Python subprocess: \(error.localizedDescription)")
        }

        // Wait for socket to become available (up to 5 seconds)
        let deadline = Date().addingTimeInterval(5.0)
        var socketReady = false
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: sockURL.path) {
                socketReady = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000) // 50ms
        }

        guard socketReady else {
            stop()
            throw MLXStationError.subprocessFailed("Timed out waiting for Python IPC socket to be created")
        }

        return sockURL.path
    }

    public func stop() {
        guard let proc = process else {
            cleanupSocket()
            return
        }

        if proc.isRunning {
            proc.terminate() // Sends SIGTERM

            // Wait up to 3 seconds for graceful shutdown
            let startTime = Date()
            while proc.isRunning && Date().timeIntervalSince(startTime) < 3.0 {
                Thread.sleep(forTimeInterval: 0.1)
            }

            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }

        self.process = nil
        cleanupSocket()
    }

    private func handleProcessTerminated(status: Int32) {
        self.process = nil
        cleanupSocket()
        self.terminationHandler?(status)
    }

    private func cleanupSocket() {
        if let sock = socketURL {
            try? FileManager.default.removeItem(at: sock)
            self.socketURL = nil
        }
    }

    public static func clearPythonCache() {
        PythonPathCache.shared.clear()
    }

    public static func probePython(executableURL: URL) -> PythonEnvironmentInfo? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executableURL.path) else { return nil }

        let script = "import sys\nv = sys.version.split()[0]\ntry:\n import mlx_lm\n print('MLX_OK|' + v + '|' + getattr(mlx_lm, '__version__', 'unknown'))\nexcept Exception:\n print('MLX_MISSING|' + v)"

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["-c", script]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                return PythonEnvironmentInfo(
                    executableURL: executableURL,
                    hasMLX: false,
                    pythonVersion: nil,
                    mlxVersion: nil
                )
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return PythonEnvironmentInfo(
                    executableURL: executableURL,
                    hasMLX: false,
                    pythonVersion: nil,
                    mlxVersion: nil
                )
            }

            for line in output.components(separatedBy: .newlines) {
                let parts = line.split(separator: "|")
                if parts.count >= 3 && parts[0] == "MLX_OK" {
                    return PythonEnvironmentInfo(
                        executableURL: executableURL,
                        hasMLX: true,
                        pythonVersion: String(parts[1]),
                        mlxVersion: String(parts[2])
                    )
                } else if parts.count >= 2 && parts[0] == "MLX_MISSING" {
                    return PythonEnvironmentInfo(
                        executableURL: executableURL,
                        hasMLX: false,
                        pythonVersion: String(parts[1]),
                        mlxVersion: nil
                    )
                }
            }

            return PythonEnvironmentInfo(
                executableURL: executableURL,
                hasMLX: false,
                pythonVersion: nil,
                mlxVersion: nil
            )
        } catch {
            return nil
        }
    }

    public static func candidatePythonPaths() -> [String] {
        var paths: [String] = []

        if let envPython = ProcessInfo.processInfo.environment["PYTHON_PATH"] {
            paths.append(envPython)
        }

        if let venv = ProcessInfo.processInfo.environment["VIRTUAL_ENV"] {
            paths.append("\(venv)/bin/python3")
        }

        let home = NSHomeDirectory()
        paths.append("\(home)/.mlx-station/venv/bin/python3")
        paths.append("\(home)/.mlx-station/.venv/bin/python3")
        paths.append("\(home)/.venv/bin/python3")

        paths.append("/Library/Frameworks/Python.framework/Versions/3.13/bin/python3")
        paths.append("/Library/Frameworks/Python.framework/Versions/3.12/bin/python3")
        paths.append("/Library/Frameworks/Python.framework/Versions/3.11/bin/python3")
        paths.append("/Library/Frameworks/Python.framework/Versions/Current/bin/python3")

        let whichProc = Process()
        whichProc.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichProc.arguments = ["-a", "python3"]
        let pipe = Pipe()
        whichProc.standardOutput = pipe
        whichProc.standardError = Pipe()
        if (try? whichProc.run()) != nil {
            whichProc.waitUntilExit()
            if whichProc.terminationStatus == 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if let output = String(data: data, encoding: .utf8) {
                    for line in output.components(separatedBy: .newlines) {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && trimmed != "/usr/bin/python3" {
                            paths.append(trimmed)
                        }
                    }
                }
            }
        }

        paths.append("/opt/homebrew/bin/python3.13")
        paths.append("/opt/homebrew/bin/python3.12")
        paths.append("/opt/homebrew/bin/python3.11")
        paths.append("/opt/homebrew/bin/python3")
        paths.append("/usr/local/bin/python3.13")
        paths.append("/usr/local/bin/python3.12")
        paths.append("/usr/local/bin/python3.11")
        paths.append("/usr/local/bin/python3")
        paths.append("\(home)/.pyenv/shims/python3")
        paths.append("\(home)/miniforge3/bin/python3")
        paths.append("\(home)/miniconda3/bin/python3")
        paths.append("\(home)/anaconda3/bin/python3")
        paths.append("/opt/homebrew/Caskroom/miniforge/base/bin/python3")
        paths.append("/opt/homebrew/Caskroom/miniconda/base/bin/python3")
        paths.append("/usr/bin/python3")

        var seen = Set<String>()
        var deduped: [String] = []
        for p in paths {
            if !seen.contains(p) {
                seen.insert(p)
                deduped.append(p)
            }
        }
        return deduped
    }

    public static func inspectPythonEnvironment(customURL: URL? = nil) -> PythonEnvironmentInfo? {
        if let custom = customURL {
            return probePython(executableURL: custom)
        }

        if let cached = PythonPathCache.shared.getInfo(),
           FileManager.default.isExecutableFile(atPath: cached.executableURL.path) {
            return cached
        }

        var firstViablePython: PythonEnvironmentInfo? = nil
        let fm = FileManager.default

        for path in candidatePythonPaths() {
            guard fm.isExecutableFile(atPath: path) else { continue }
            let url = URL(fileURLWithPath: path)
            if let info = probePython(executableURL: url) {
                if info.hasMLX {
                    PythonPathCache.shared.setInfo(info)
                    PythonPathCache.shared.setURL(info.executableURL)
                    return info
                }
                if firstViablePython == nil {
                    firstViablePython = info
                }
            }
        }

        if let fallback = firstViablePython {
            PythonPathCache.shared.setInfo(fallback)
            return fallback
        }

        return nil
    }

    public static func resolvePythonExecutable(customURL: URL? = nil) throws -> URL {
        if let custom = customURL {
            let fm = FileManager.default
            guard fm.isExecutableFile(atPath: custom.path) else {
                throw MLXStationError.subprocessFailed("Custom Python executable does not exist or is not executable: \(custom.path)")
            }
            if let info = probePython(executableURL: custom) {
                if info.hasMLX {
                    return custom
                } else {
                    throw MLXStationError.subprocessFailed("Custom Python at '\(custom.path)' does not have 'mlx_lm' installed. Install it with: \(custom.path) -m pip install mlx-lm")
                }
            }
            return custom
        }

        if let cached = PythonPathCache.shared.getURL(),
           FileManager.default.isExecutableFile(atPath: cached.path) {
            return cached
        }

        let info = inspectPythonEnvironment()
        guard let resolvedInfo = info else {
            throw MLXStationError.subprocessFailed("No viable Python 3 executable found on system. Please install Python 3.11+ and 'mlx-lm'.")
        }

        if resolvedInfo.hasMLX {
            PythonPathCache.shared.setURL(resolvedInfo.executableURL)
            return resolvedInfo.executableURL
        }

        throw MLXStationError.subprocessFailed("Python 3 found at '\(resolvedInfo.executableURL.path)', but 'mlx_lm' module is not installed. Please install it with: pip3 install mlx-lm, or configure a valid Python environment in Settings.")
    }

    private func resolvePythonExecutable() throws -> URL {
        try Self.resolvePythonExecutable(customURL: customPythonURL)
    }

    private func resolveRunnerScript() throws -> URL {
        if let script = runnerScriptURL, FileManager.default.fileExists(atPath: script.path) {
            return script
        }

        let fm = FileManager.default

        // 1. Check environment variable override
        if let envPath = ProcessInfo.processInfo.environment["MLX_RUNNER_PATH"],
           fm.fileExists(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }

        // 2. Check Bundle.main and its resource locations
        if let resURL = Bundle.main.url(forResource: "runner", withExtension: "py"),
           fm.fileExists(atPath: resURL.path) {
            return resURL
        }

        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("runner.py"),
           fm.fileExists(atPath: resURL.path) {
            return resURL
        }

        if let pyRuntimeURL = Bundle.main.resourceURL?.appendingPathComponent("PythonRuntime/runner.py"),
           fm.fileExists(atPath: pyRuntimeURL.path) {
            return pyRuntimeURL
        }

        let bundleURL = Bundle.main.bundleURL
        let directBundleCandidates = [
            bundleURL.appendingPathComponent("Contents/Resources/runner.py"),
            bundleURL.appendingPathComponent("Contents/Resources/PythonRuntime/runner.py"),
            bundleURL.appendingPathComponent("Contents/MacOS/runner.py"),
            bundleURL.appendingPathComponent("Contents/SharedSupport/runner.py")
        ]
        for candidate in directBundleCandidates {
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        // Check embedded bundles inside resourceURL (e.g. MLXStation_MLXStationApp.bundle)
        if let resourceURL = Bundle.main.resourceURL,
           let enumerator = fm.enumerator(at: resourceURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                if fileURL.lastPathComponent == "runner.py" && fm.fileExists(atPath: fileURL.path) {
                    return fileURL
                }
            }
        }

        // 3. Search relative to executable location (standalone binary or development)
        if let executableURL = Bundle.main.executableURL {
            let execDir = executableURL.deletingLastPathComponent()
            let execCandidates = [
                execDir.appendingPathComponent("runner.py"),
                execDir.appendingPathComponent("../Resources/runner.py"),
                execDir.appendingPathComponent("../Resources/PythonRuntime/runner.py")
            ]
            for candidate in execCandidates {
                let resolved = candidate.standardizedFileURL
                if fm.fileExists(atPath: resolved.path) {
                    return resolved
                }
            }

            // Walk upwards from executable directory (up to 6 levels) looking for project tree
            var searchDir = execDir
            for _ in 0..<6 {
                let checkSources = searchDir.appendingPathComponent("Sources/PythonRuntime/runner.py")
                if fm.fileExists(atPath: checkSources.path) {
                    return checkSources
                }
                let checkDirect = searchDir.appendingPathComponent("runner.py")
                if fm.fileExists(atPath: checkDirect.path) {
                    return checkDirect
                }
                let parent = searchDir.deletingLastPathComponent()
                if parent.path == searchDir.path { break }
                searchDir = parent
            }
        }

        // 4. Search directory tree relative to current working directory
        let currentDir = URL(fileURLWithPath: fm.currentDirectoryPath)
        var cwdSearch = currentDir
        for _ in 0..<4 {
            let candidateSources = cwdSearch.appendingPathComponent("Sources/PythonRuntime/runner.py")
            if fm.fileExists(atPath: candidateSources.path) {
                return candidateSources
            }
            let candidateDirect = cwdSearch.appendingPathComponent("runner.py")
            if fm.fileExists(atPath: candidateDirect.path) {
                return candidateDirect
            }
            let parent = cwdSearch.deletingLastPathComponent()
            if parent.path == cwdSearch.path { break }
            cwdSearch = parent
        }

        // 5. Application Support directory
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let appSupportCandidate = appSupport.appendingPathComponent("MLXStation/runner.py")
            if fm.fileExists(atPath: appSupportCandidate.path) {
                return appSupportCandidate
            }
        }

        throw MLXStationError.subprocessFailed("Could not locate runner.py script")
    }
}
