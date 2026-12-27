import Foundation
import ArgumentParser

public struct ProcessCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "ps",
        abstract: "Show active models loaded in unified memory, or unload the current model."
    )

    @Flag(name: .long, help: "Immediately unload the active model from unified memory (RAM/GPU).")
    public var stop: Bool = false

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        if stop {
            do {
                let success = try await client.stopActiveModel()
                if success {
                    print(ANSIColor.colorize("Model został pomyślnie wyładowany z pamięci Unified Memory.", color: .green))
                } else {
                    print(ANSIColor.colorize("Żaden model nie był aktywny w pamięci lub serwer zwrócił błąd.", color: .yellow))
                }
            } catch {
                print(ANSIColor.colorize("Błąd zatrzymywania modelu: \(error.localizedDescription)", color: .red))
                throw ExitCode(1)
            }
            return
        }

        do {
            let info = try await client.getProcessInfo()
            guard let modelName = info.model, !modelName.isEmpty else {
                print("Brak aktywnego modelu w pamięci Unified Memory.")
                return
            }

            let headers = ["MODEL W PAMIĘCI", "SILNIK", "PAMIĘĆ VRAM", "STATUS", "BEZCZYNNOŚĆ (KEEP-ALIVE)"]

            let vramStr = TableRenderer.formatBytes(info.vramBytes ?? 0)
            let engineStr = info.engine ?? "native_swift"
            let statusStr = info.status
            let keepAliveStr: String
            if let seconds = info.keepAliveRemainingSeconds {
                keepAliveStr = "\(seconds)s"
            } else {
                keepAliveStr = "-"
            }

            let rows = [[modelName, engineStr, statusStr, keepAliveStr, vramStr]]
            let table = TableRenderer.render(headers: headers, rows: rows)
            print(table)
        } catch {
            print(ANSIColor.colorize("Błąd pobierania informacji o procesie: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
