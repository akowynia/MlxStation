import Foundation
import ArgumentParser

public struct ListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "ls",
        abstract: "List all downloaded and registered models.",
        aliases: ["list"]
    )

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

        do {
            let models = try await client.listModels()
            guard !models.isEmpty else {
                print("Brak zarejestrowanych modeli. Użyj 'mlxctl pull <nazwa_repozytorium>', aby pobrać model.")
                return
            }

            let headers = ["NAZWA MODELU", "ROZMIAR", "KWANTYZACJA", "WOLUMEN", "DATA DODANIA"]
            let rows: [[String]] = models.map { item in
                let sizeStr = TableRenderer.formatBytes(item.size ?? 0)
                let quantStr = item.details?.quantizationLevel ?? "-"
                let volStr = item.volumeAlias ?? "domyślny"
                let dateStr = TableRenderer.formatDate(item.modifiedAt)
                return [item.name, sizeStr, quantStr, volStr, dateStr]
            }

            let table = TableRenderer.render(headers: headers, rows: rows)
            print(table)
        } catch {
            print(ANSIColor.colorize("Błąd pobierania listy modeli: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
