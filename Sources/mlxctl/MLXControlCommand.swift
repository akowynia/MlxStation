import Foundation
import ArgumentParser

@main
public struct MLXControlCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "mlxctl",
        abstract: "MLX-Station CLI: Native management interface for Apple Silicon local LLM daemon.",
        version: "0.1.0",
        subcommands: [
            RunCommand.self,
            PullCommand.self,
            ListCommand.self,
            ProcessCommand.self,
            RemoveCommand.self,
            StatsCommand.self,
            TopCommand.self,
            StorageCommand.self,
            BenchmarkCommand.self,
            IntegrateCommand.self,
            KBCommand.self,
            ServiceCommand.self
        ],
        defaultSubcommand: ListCommand.self
    )

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434 or MLX_HOST).")
    public var host: String?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}
}
