import Foundation
import ArgumentParser

public struct PullCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "pull",
        abstract: "Download and register a model from Hugging Face Hub."
    )

    @Argument(help: "Hugging Face model repository identifier (e.g. mlx-community/Qwen2.5-Coder-32B-Instruct-4bit).")
    public var model: String

    @Option(name: .long, help: "Target storage pool alias (e.g. nvme-1).")
    public var storage: String?

    @Option(name: .long, help: "Preferred execution engine (swift or python).")
    public var engine: String?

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

        print("Pobieranie modelu \(ANSIColor.bold(model))...")
        let progressBar = ProgressBar()

        do {
            let stream = client.pullModelStream(
                name: model,
                storage: storage,
                engine: engine
            )

            for try await progress in stream {
                if let completed = progress.completed, let total = progress.total, total > 0 {
                    progressBar.update(
                        completedBytes: completed,
                        totalBytes: total,
                        prefix: "Pobieranie:"
                    )
                } else if progress.status == "success" {
                    progressBar.finish(message: ANSIColor.colorize("Pobrano pomyślnie model '\(model)'.", color: .green, bold: true))
                    return
                } else {
                    progressBar.finish(message: ANSIColor.dim(progress.status))
                }
            }
            progressBar.finish(message: ANSIColor.colorize("Pobieranie zakończone dla '\(model)'.", color: .green))
        } catch {
            progressBar.finish(message: "\n" + ANSIColor.colorize("Błąd pobierania: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
