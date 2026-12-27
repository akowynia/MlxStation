import Foundation
import ArgumentParser

public struct RunCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a model in single-shot mode or launch interactive REPL."
    )

    @Argument(help: "The model name or Hugging Face repository identifier.")
    public var model: String

    @Argument(help: "Optional prompt for single-shot generation. If omitted, starts interactive REPL.")
    public var prompt: String?

    @Option(name: .long, help: "System prompt for the conversation.")
    public var system: String?

    @Option(name: .long, help: "Generation temperature (e.g. 0.7).")
    public var temperature: Double?

    @Option(name: [.customLong("max-tokens"), .customLong("max_tokens")], help: "Maximum tokens to generate.")
    public var maxTokens: Int?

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

        if let singlePrompt = prompt, !singlePrompt.isEmpty {
            var messages: [ChatMessage] = []
            if let sys = system, !sys.isEmpty {
                messages.append(ChatMessage(role: "system", content: sys))
            }
            messages.append(ChatMessage(role: "user", content: singlePrompt))

            let overlay = LiveMetricsOverlay()
            overlay.recordTokenStart()

            do {
                let stream = client.chatStream(
                    model: model,
                    messages: messages,
                    temperature: temperature,
                    maxTokens: maxTokens
                )

                for try await chunk in stream {
                    for choice in chunk.choices {
                        if let delta = choice.delta.content, !delta.isEmpty {
                            print(delta, terminator: "")
                            fflush(stdout)
                            overlay.recordTokenReceived()
                            overlay.updateInFlight()
                        }
                    }
                }
                overlay.finish()
                print()
            } catch {
                print("\n" + ANSIColor.colorize("Błąd generowania: \(error.localizedDescription)", color: .red))
                throw ExitCode(1)
            }
        } else {
            let repl = InteractiveREPL(
                model: model,
                client: client,
                systemPrompt: system
            )
            await repl.start()
        }
    }
}
