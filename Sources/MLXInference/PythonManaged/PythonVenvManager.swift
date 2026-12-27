import Foundation
import MLXCore

public struct PythonVenvStatus: Sendable, Equatable {
    public let exists: Bool
    public let pythonURL: URL
    public let pythonVersion: String?
    public let mlxVersion: String?
    public let mlxLMVersion: String?
    public let mlxVLMVersion: String?
    public let mlxAudioVersion: String?
    public let outlinesInstalled: Bool
    public let uvAvailable: Bool

    public var isReady: Bool {
        exists && mlxLMVersion != nil
    }

    public init(
        exists: Bool,
        pythonURL: URL,
        pythonVersion: String? = nil,
        mlxVersion: String? = nil,
        mlxLMVersion: String? = nil,
        mlxVLMVersion: String? = nil,
        mlxAudioVersion: String? = nil,
        outlinesInstalled: Bool = false,
        uvAvailable: Bool = false
    ) {
        self.exists = exists
        self.pythonURL = pythonURL
        self.pythonVersion = pythonVersion
        self.mlxVersion = mlxVersion
        self.mlxLMVersion = mlxLMVersion
        self.mlxVLMVersion = mlxVLMVersion
        self.mlxAudioVersion = mlxAudioVersion
        self.outlinesInstalled = outlinesInstalled
        self.uvAvailable = uvAvailable
    }
}

public struct VenvCommandSpec: Sendable, Equatable {
    public let executableURL: URL
    public let arguments: [String]
}

public actor PythonVenvManager {
    private var activeProcess: Process?
    private var isCancelled = false

    public init() {}

    public static func defaultVenvDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent(".mlx-station", isDirectory: true)
            .appendingPathComponent("venv", isDirectory: true)
    }

    public static func pythonBinary(in venvDirectory: URL) -> URL {
        venvDirectory
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("python3", isDirectory: false)
    }

    public static func findUVExecutable(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let fm = FileManager.default
        let candidates = [
            homeDirectory.appendingPathComponent(".local", isDirectory: true).appendingPathComponent("bin", isDirectory: true).appendingPathComponent("uv"),
            URL(fileURLWithPath: "/opt/homebrew/bin/uv"),
            URL(fileURLWithPath: "/usr/local/bin/uv"),
            homeDirectory.appendingPathComponent(".cargo", isDirectory: true).appendingPathComponent("bin", isDirectory: true).appendingPathComponent("uv")
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static func findBasePythonExecutable() -> URL? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func buildCreateCommands(
        venvDirectory: URL,
        uvURL: URL?,
        basePythonURL: URL?,
        includeVLM: Bool,
        includeAudio: Bool = false
    ) throws -> [VenvCommandSpec] {
        let venvPython = pythonBinary(in: venvDirectory)
        var packages = ["mlx", "mlx-lm"]
        if includeVLM {
            packages.append("mlx-vlm")
        }
        if includeAudio {
            packages.append("mlx-audio")
        }

        if let uvURL {
            var createArgs = ["venv", venvDirectory.path, "--clear"]
            if let basePythonURL {
                createArgs += ["--python", basePythonURL.path]
            }
            let installArgs = ["pip", "install", "--python", venvPython.path, "--upgrade"] + packages
            return [
                VenvCommandSpec(executableURL: uvURL, arguments: createArgs),
                VenvCommandSpec(executableURL: uvURL, arguments: installArgs)
            ]
        }

        guard let basePythonURL else {
            throw MLXStationError.subprocessFailed("No base Python 3 executable or 'uv' found on this Mac.")
        }

        return [
            VenvCommandSpec(executableURL: basePythonURL, arguments: ["-m", "venv", "--clear", venvDirectory.path]),
            VenvCommandSpec(executableURL: venvPython, arguments: ["-m", "pip", "install", "--upgrade", "pip"] + packages)
        ]
    }

    public static func buildUpgradeCommands(
        venvDirectory: URL,
        uvURL: URL?,
        includeVLM: Bool,
        includeAudio: Bool = false
    ) throws -> [VenvCommandSpec] {
        let venvPython = pythonBinary(in: venvDirectory)
        guard FileManager.default.isExecutableFile(atPath: venvPython.path) else {
            throw MLXStationError.subprocessFailed("Managed venv Python executable does not exist yet.")
        }

        var packages = ["mlx", "mlx-lm"]
        if includeVLM {
            packages.append("mlx-vlm")
        }
        if includeAudio {
            packages.append("mlx-audio")
        }

        if let uvURL {
            return [
                VenvCommandSpec(
                    executableURL: uvURL,
                    arguments: ["pip", "install", "--python", venvPython.path, "--upgrade"] + packages
                )
            ]
        }
        return [
            VenvCommandSpec(
                executableURL: venvPython,
                arguments: ["-m", "pip", "install", "--upgrade"] + packages
            )
        ]
    }

    public static func inspectStatus(
        venvDirectory: URL = defaultVenvDirectory(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> PythonVenvStatus {
        let pythonURL = pythonBinary(in: venvDirectory)
        let uvAvailable = findUVExecutable(homeDirectory: homeDirectory) != nil
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            return PythonVenvStatus(exists: false, pythonURL: pythonURL, uvAvailable: uvAvailable)
        }

        let probeScript = """
        import sys, importlib.util
        def ver(mod):
            try:
                m = __import__(mod)
                return getattr(m, '__version__', 'installed')
            except Exception:
                return ''
        outlines_ok = '1' if importlib.util.find_spec('outlines') is not None else '0'
        print('|'.join([sys.version.split()[0], ver('mlx'), ver('mlx_lm'), ver('mlx_vlm'), outlines_ok, ver('mlx_audio')]))
        """

        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = ["-c", probeScript]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let line = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 5 {
                let audioVer: String? = (parts.count >= 6 && !parts[5].isEmpty) ? parts[5] : nil
                return PythonVenvStatus(
                    exists: true,
                    pythonURL: pythonURL,
                    pythonVersion: parts[0].isEmpty ? nil : parts[0],
                    mlxVersion: parts[1].isEmpty ? nil : parts[1],
                    mlxLMVersion: parts[2].isEmpty ? nil : parts[2],
                    mlxVLMVersion: parts[3].isEmpty ? nil : parts[3],
                    mlxAudioVersion: audioVer,
                    outlinesInstalled: parts[4] == "1",
                    uvAvailable: uvAvailable
                )
            }
        } catch {
            // Fall through to minimal status
        }

        return PythonVenvStatus(exists: true, pythonURL: pythonURL, uvAvailable: uvAvailable)
    }

    public func cancel() {
        isCancelled = true
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
    }

    public nonisolated func createOrRepairVenv(
        venvDirectory: URL = defaultVenvDirectory(),
        includeVLM: Bool = false,
        includeAudio: Bool = false
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.runSteps(upgradeOnly: false, venvDirectory: venvDirectory, includeVLM: includeVLM, includeAudio: includeAudio, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await self.cancel() }
            }
        }
    }

    public nonisolated func upgradePackages(
        venvDirectory: URL = defaultVenvDirectory(),
        includeVLM: Bool = false,
        includeAudio: Bool = false
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.runSteps(upgradeOnly: true, venvDirectory: venvDirectory, includeVLM: includeVLM, includeAudio: includeAudio, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await self.cancel() }
            }
        }
    }

    private func runSteps(
        upgradeOnly: Bool,
        venvDirectory: URL,
        includeVLM: Bool,
        includeAudio: Bool,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async {
        isCancelled = false
        let fm = FileManager.default
        do {
            let parent = venvDirectory.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            let uvURL = Self.findUVExecutable()
            let basePython = Self.findBasePythonExecutable()
            let steps: [VenvCommandSpec]
            if upgradeOnly {
                steps = try Self.buildUpgradeCommands(venvDirectory: venvDirectory, uvURL: uvURL, includeVLM: includeVLM, includeAudio: includeAudio)
            } else {
                steps = try Self.buildCreateCommands(
                    venvDirectory: venvDirectory,
                    uvURL: uvURL,
                    basePythonURL: basePython,
                    includeVLM: includeVLM,
                    includeAudio: includeAudio
                )
            }

            let env: [String: String] = [
                "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:\(fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path)",
                "HOME": fm.homeDirectoryForCurrentUser.path,
                "PYTHONUNBUFFERED": "1"
            ]

            for step in steps {
                continuation.yield("$ \(step.executableURL.lastPathComponent) \(step.arguments.joined(separator: " "))")

                let proc = Process()
                proc.executableURL = step.executableURL
                proc.arguments = step.arguments
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                    for line in text.split(whereSeparator: \.isNewline) {
                        continuation.yield(String(line))
                    }
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                    for line in text.split(whereSeparator: \.isNewline) {
                        continuation.yield(String(line))
                    }
                }

                self.activeProcess = proc
                try proc.run()

                while proc.isRunning {
                    if Task.isCancelled || self.isCancelled {
                        proc.terminate()
                        break
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                proc.waitUntilExit()

                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                self.activeProcess = nil

                if Task.isCancelled || self.isCancelled {
                    continuation.finish(throwing: CancellationError())
                    return
                }
                guard proc.terminationStatus == 0 else {
                    throw MLXStationError.subprocessFailed("Python environment setup exited with code \(proc.terminationStatus)")
                }
            }

            SubprocessManager.clearPythonCache()
            continuation.yield("Managed Python MLX environment is ready.")
            continuation.finish()
        } catch {
            self.activeProcess = nil
            continuation.finish(throwing: error)
        }
    }
}
