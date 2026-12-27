import Foundation
import ArgumentParser
import Darwin
import MLXCore

private final class TerminalSessionGuard: @unchecked Sendable {
    private var originalTermios = termios()
    private var hasSavedTermios = false
    private let isTTY: Bool

    init() {
        self.isTTY = isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
        if isTTY {
            if tcgetattr(STDIN_FILENO, &originalTermios) == 0 {
                hasSavedTermios = true
                var raw = originalTermios
                raw.c_lflag &= ~UInt(ICANON | ECHO)
                withUnsafeMutablePointer(to: &raw.c_cc) { ptr in
                    ptr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                        cc[Int(VMIN)] = 0
                        cc[Int(VTIME)] = 0
                    }
                }
                tcsetattr(STDIN_FILENO, TCSANOW, &raw)
            }
            ANSIColor.hideCursor()
        }
    }

    func pollKey() -> UInt8? {
        guard isTTY else { return nil }
        var ch: UInt8 = 0
        let count = read(STDIN_FILENO, &ch, 1)
        return count == 1 ? ch : nil
    }

    func restore() {
        if hasSavedTermios {
            tcsetattr(STDIN_FILENO, TCSANOW, &originalTermios)
            hasSavedTermios = false
        }
        if isTTY {
            ANSIColor.showCursor()
        }
    }

    deinit {
        restore()
    }
}

public struct TopCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "top",
        abstract: "Real-time Apple Silicon hardware & AI workload monitor (fluidtop-style)."
    )

    @Option(name: .long, help: "Refresh interval in seconds (0.2 to 60.0).")
    public var interval: Double = 1.0

    @Option(name: .long, help: "Power averaging window in seconds (1 to 300).")
    public var avg: Double = 30.0

    @Flag(name: .long, help: "Show individual CPU core utilization bars.")
    public var showCores: Bool = false

    @Flag(name: .long, help: "Print a single snapshot and exit.")
    public var once: Bool = false

    @Flag(name: .long, help: "Output telemetry snapshots as JSON.")
    public var json: Bool = false

    @Flag(name: .long, help: "Use /usr/bin/powermetrics (requires root/sudo privileges).")
    public var powermetrics: Bool = false

    @Flag(name: .long, help: "Fetch hardware telemetry from the MLXStation daemon API instead of sampling locally.")
    public var remote: Bool = false

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func validate() throws {
        guard interval.isFinite, (0.2...60.0).contains(interval) else {
            throw ValidationError("Interval must be between 0.2 and 60.0 seconds.")
        }
        guard avg.isFinite, (1.0...300.0).contains(avg) else {
            throw ValidationError("Averaging window must be between 1 and 300 seconds.")
        }
        if powermetrics && remote {
            throw ValidationError("--powermetrics cannot be combined with --remote.")
        }
    }

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress)

        if remote {
            try await runRemote(client: client)
            return
        }

        var usePowermetrics = powermetrics
        if usePowermetrics && geteuid() != 0 {
            if once || json || isatty(STDIN_FILENO) == 0 {
                fputs("Error: --powermetrics requires root privileges. Run 'sudo mlxctl top --powermetrics'.\n", stderr)
                throw ExitCode(1)
            }
            fputs("Note: --powermetrics requires root privileges (run 'sudo mlxctl top --powermetrics').\n", stderr)
            fputs("Press [Enter] to continue in rootless IOReport mode, or Ctrl-C to abort: ", stderr)
            _ = readLine()
            usePowermetrics = false
        }

        let monitor = AppleSiliconTelemetryMonitor()
        // Initial short warmup so delta counters (Mach CPU ticks & IOReport) have a valid baseline on first render.
        _ = await monitor.sampleNow(averagingWindowSeconds: avg)
        try? await Task.sleep(nanoseconds: 250_000_000)

        if once {
            var snap = await monitor.sampleNow(averagingWindowSeconds: avg)
            if usePowermetrics, let pm = samplePowermetricsOnce(intervalSeconds: min(1.0, interval)) {
                snap = mergePowermetrics(pm, into: snap)
            }
            let inf = await fetchInferenceStatus(client: client)
            try outputSingle(snapshot: snap, history: [snap], inference: inf, showCores: showCores)
            return
        }

        let sessionGuard = TerminalSessionGuard()
        defer { sessionGuard.restore() }

        let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        var shouldStop = false
        sigIntSource.setEventHandler {
            shouldStop = true
            sessionGuard.restore()
            Foundation.exit(0)
        }
        sigTermSource.setEventHandler {
            shouldStop = true
            sessionGuard.restore()
            Foundation.exit(0)
        }
        sigIntSource.resume()
        sigTermSource.resume()
        defer {
            sigIntSource.cancel()
            sigTermSource.cancel()
        }

        var coresVisible = showCores
        var paused = false
        var lastSnapshot: AppleSiliconTelemetrySnapshot?
        var lastInference: FluidTopInferenceStatus?

        while !shouldStop {
            if !paused {
                var snap = await monitor.sampleNow(averagingWindowSeconds: avg)
                if usePowermetrics, let pm = samplePowermetricsOnce(intervalSeconds: min(1.0, interval)) {
                    snap = mergePowermetrics(pm, into: snap)
                }
                lastSnapshot = snap
                lastInference = await fetchInferenceStatus(client: client)
            }

            if let snap = lastSnapshot {
                let history = await monitor.recentHistory(limit: 40)
                if json {
                    try printJSON(snapshot: snap)
                } else {
                    if isatty(STDOUT_FILENO) != 0 {
                        ANSIColor.clearScreen()
                    }
                    let rendered = FluidTopRenderer.render(
                        snapshot: snap,
                        history: history,
                        inference: lastInference,
                        showCores: coresVisible,
                        paused: paused,
                        width: ANSIColor.terminalWidth(),
                        useColor: ANSIColor.isColorSupported,
                        interactiveHints: isatty(STDIN_FILENO) != 0
                    )
                    print(rendered)
                    fflush(stdout)
                }
            }

            let stepNs: UInt64 = 100_000_000
            let totalSteps = max(1, Int((interval * 1_000_000_000.0) / Double(stepNs)))
            for _ in 0..<totalSteps {
                if let key = sessionGuard.pollKey() {
                    if key == UInt8(ascii: "q") || key == UInt8(ascii: "Q") {
                        shouldStop = true
                        break
                    } else if key == UInt8(ascii: "c") || key == UInt8(ascii: "C") {
                        coresVisible.toggle()
                        break
                    } else if key == UInt8(ascii: "p") || key == UInt8(ascii: "P") {
                        paused.toggle()
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: stepNs)
            }
        }
    }

    private func runRemote(client: DaemonAPIClient) async throws {
        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: client.host).localizedDescription)
            throw ExitCode(2)
        }

        struct RemotePayload: Codable {
            let telemetry: AppleSiliconTelemetrySnapshot
            let inference: DaemonAPIClient.InferenceTelemetrySummaryDTO
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var history: [AppleSiliconTelemetrySnapshot] = []

        repeat {
            let data = try await client.getHardwareTelemetryData(avgWindowSeconds: avg)
            let decoded = try decoder.decode(RemotePayload.self, from: data)
            history.append(decoded.telemetry)
            if history.count > 40 {
                history.removeFirst(history.count - 40)
            }
            let inf = FluidTopInferenceStatus(
                isDaemonOnline: true,
                activeModel: decoded.inference.activeModel,
                engine: nil,
                status: decoded.inference.status,
                vramBytes: nil,
                activeRequests: decoded.inference.activeRequests
            )
            if json {
                try printJSON(snapshot: decoded.telemetry)
            } else {
                if !once && isatty(STDOUT_FILENO) != 0 {
                    ANSIColor.clearScreen()
                }
                let rendered = FluidTopRenderer.render(
                    snapshot: decoded.telemetry,
                    history: history,
                    inference: inf,
                    showCores: showCores,
                    paused: false,
                    width: ANSIColor.terminalWidth(),
                    useColor: ANSIColor.isColorSupported,
                    interactiveHints: !once && isatty(STDIN_FILENO) != 0
                )
                print(rendered)
                fflush(stdout)
            }
            if !once {
                try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        } while !once
    }

    private func outputSingle(
        snapshot: AppleSiliconTelemetrySnapshot,
        history: [AppleSiliconTelemetrySnapshot],
        inference: FluidTopInferenceStatus?,
        showCores: Bool
    ) throws {
        if json {
            try printJSON(snapshot: snapshot)
        } else {
            let rendered = FluidTopRenderer.render(
                snapshot: snapshot,
                history: history,
                inference: inference,
                showCores: showCores,
                paused: false,
                width: ANSIColor.terminalWidth(),
                useColor: ANSIColor.isColorSupported,
                interactiveHints: false
            )
            print(rendered)
        }
    }

    private func printJSON(snapshot: AppleSiliconTelemetrySnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
            fflush(stdout)
        }
    }

    private func fetchInferenceStatus(client: DaemonAPIClient) async -> FluidTopInferenceStatus {
        guard let ps = try? await client.getProcessInfo() else {
            return FluidTopInferenceStatus(isDaemonOnline: false)
        }
        return FluidTopInferenceStatus(
            isDaemonOnline: true,
            activeModel: ps.model,
            engine: ps.engine,
            status: ps.status,
            vramBytes: ps.vramBytes,
            activeRequests: ps.status == "generating" ? 1 : 0
        )
    }

    private func samplePowermetricsOnce(intervalSeconds: Double) -> PowermetricsParsedSample? {
        let intervalMs = max(200, min(5000, Int((intervalSeconds * 1000.0).rounded())))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        proc.arguments = [
            "--samplers", "cpu_power,gpu_power,ane_power,thermal",
            "-f", "plist",
            "-i", "\(intervalMs)",
            "-n", "1"
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readData(ofLength: PowermetricsSampleParser.maxPlistBytes)
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return PowermetricsSampleParser.parsePlist(data)
    }

    private func mergePowermetrics(_ pm: PowermetricsParsedSample, into snap: AppleSiliconTelemetrySnapshot) -> AppleSiliconTelemetrySnapshot {
        let updatedCPU = CPUTelemetry(
            overallPercent: snap.cpu.overallPercent,
            eClusterPercent: pm.eClusterPercent ?? snap.cpu.eClusterPercent,
            pClusterPercent: pm.pClusterPercent ?? snap.cpu.pClusterPercent,
            eClusterFreqMHz: pm.eClusterFreqMHz ?? snap.cpu.eClusterFreqMHz,
            pClusterFreqMHz: pm.pClusterFreqMHz ?? snap.cpu.pClusterFreqMHz,
            perCorePercent: snap.cpu.perCorePercent,
            eCoreCount: snap.cpu.eCoreCount,
            pCoreCount: snap.cpu.pCoreCount
        )
        let updatedGPU = GPUTelemetry(
            name: snap.gpu.name,
            utilizationPercent: pm.gpuUtilizationPercent ?? snap.gpu.utilizationPercent,
            freqMHz: pm.gpuFreqMHz ?? snap.gpu.freqMHz,
            allocatedBytes: snap.gpu.allocatedBytes,
            recommendedMaxBytes: snap.gpu.recommendedMaxBytes
        )
        let updatedANE = ANETelemetry(
            utilizationPercent: pm.aneWatts.map { min(100.0, max(0.0, ($0 / 8.0) * 100.0)) } ?? snap.ane.utilizationPercent,
            powerWatts: pm.aneWatts ?? snap.ane.powerWatts
        )
        let updatedPower = PowerTelemetry(
            cpuWatts: pm.cpuWatts ?? snap.power.cpuWatts,
            gpuWatts: pm.gpuWatts ?? snap.power.gpuWatts,
            aneWatts: pm.aneWatts ?? snap.power.aneWatts,
            dramWatts: pm.dramWatts ?? snap.power.dramWatts,
            packageWatts: pm.packageWatts ?? snap.power.packageWatts,
            averagePackageWatts: snap.power.averagePackageWatts,
            averagingWindowSeconds: snap.power.averagingWindowSeconds,
            source: .powermetrics
        )
        return AppleSiliconTelemetrySnapshot(
            chipName: snap.chipName,
            totalCores: snap.totalCores,
            estimatedMemoryBandwidthGBs: snap.estimatedMemoryBandwidthGBs,
            cpu: updatedCPU,
            gpu: updatedGPU,
            ane: updatedANE,
            power: updatedPower,
            memory: snap.memory,
            thermalLevel: pm.thermalPressure ?? snap.thermalLevel,
            powerSource: snap.powerSource,
            batteryPercent: snap.batteryPercent,
            timestamp: snap.timestamp
        )
    }
}
