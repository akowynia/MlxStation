import Foundation
import ArgumentParser

public struct RemoveCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Remove model weights from disk and unregister from database."
    )

    @Argument(help: "Name or identifier of the model to remove.")
    public var model: String

    @Flag(name: [.short, .long], help: "Automatically confirm removal without prompting.")
    public var yes: Bool = false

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

        if !yes {
            print("Czy na pewno chcesz usunąć model '\(model)'? [y/N]: ", terminator: "")
            fflush(stdout)
            guard let input = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  input == "y" || input == "yes" || input == "t" || input == "tak" else {
                print("Anulowano usuwanie modelu.")
                return
            }
        }

        do {
            let deleted = try await client.removeModel(name: model)
            if deleted {
                print(ANSIColor.colorize("Pomyślnie usunięto model '\(model)'.", color: .green))
            } else {
                print(ANSIColor.colorize("Nie znaleziono modelu '\(model)' lub nie udało się go usunąć.", color: .yellow))
            }
        } catch {
            print(ANSIColor.colorize("Błąd usuwania modelu: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
