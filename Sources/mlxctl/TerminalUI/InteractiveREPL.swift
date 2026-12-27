import Foundation
import Darwin

public final class InteractiveREPL: @unchecked Sendable {
    private let model: String
    private let client: DaemonAPIClient
    private var history: [ChatMessage] = []
    private let metricsOverlay = LiveMetricsOverlay(isEnabled: true)
    private var isGenerating: Bool = false
    private var currentGenerationTask: Task<String, Never>?

    public init(
        model: String,
        client: DaemonAPIClient,
        systemPrompt: String? = "Jesteś pomocnym asystentem AI działającym lokalnie na Apple Silicon przez MLX-Station."
    ) {
        self.model = model
        self.client = client
        if let sys = systemPrompt, !sys.isEmpty {
            self.history.append(ChatMessage(role: "system", content: sys))
        }
    }

    public func start() async {
        printBanner()

        // Handle SIGINT (Ctrl+C)
        signal(SIGINT, SIG_IGN)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigintSource.setEventHandler { [weak self] in
            guard let self = self else { return }
            if self.isGenerating {
                self.currentGenerationTask?.cancel()
                self.isGenerating = false
                ANSIColor.showCursor()
                print("\n" + ANSIColor.colorize("[Generowanie przerwane]", color: .yellow))
            } else {
                print("\n(Użyj /exit aby wyjść z REPL)")
                print(ANSIColor.colorize(">>> ", color: .green, bold: true), terminator: "")
                fflush(stdout)
            }
        }
        sigintSource.resume()

        defer {
            sigintSource.cancel()
            signal(SIGINT, SIG_DFL)
            ANSIColor.showCursor()
        }

        while true {
            print(ANSIColor.colorize(">>> ", color: .green, bold: true), terminator: "")
            fflush(stdout)

            guard let rawLine = readLine() else {
                // EOF (Ctrl+D)
                print("\nDo widzenia!")
                break
            }

            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                continue
            }

            if line.hasPrefix("/") {
                let shouldContinue = handleSpecialCommand(line)
                if !shouldContinue {
                    break
                }
                continue
            }

            await handleUserMessage(line)
        }
    }

    private func printBanner() {
        print(ANSIColor.bold("=================================================="))
        print(ANSIColor.colorize("MLX-Station Interactive REPL", color: .cyan, bold: true))
        print("Model: \(ANSIColor.bold(model))")
        print("Komendy specjalne: /exit, /clear, /metrics, /system <prompt>")
        print(ANSIColor.bold("=================================================="))
    }

    private func handleSpecialCommand(_ command: String) -> Bool {
        if command == "/exit" || command == "/quit" {
            print("Do widzenia!")
            return false
        } else if command == "/clear" {
            ANSIColor.clearScreen()
            printBanner()
            return true
        } else if command == "/metrics" {
            let active = metricsOverlay.toggle()
            print("Pasek metryk telemetrii: \(active ? "WŁĄCZONY" : "WYŁĄCZONY")")
            return true
        } else if command.hasPrefix("/system ") {
            let newSys = String(command.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            history.removeAll { $0.role == "system" }
            if !newSys.isEmpty {
                history.insert(ChatMessage(role: "system", content: newSys), at: 0)
                print(ANSIColor.dim("Zaktualizowano prompt systemowy."))
            } else {
                print(ANSIColor.dim("Usunięto prompt systemowy."))
            }
            return true
        } else {
            print(ANSIColor.colorize("Nieznane polecenie: \(command). Dostępne: /exit, /clear, /metrics, /system", color: .yellow))
            return true
        }
    }

    private func handleUserMessage(_ text: String) async {
        history.append(ChatMessage(role: "user", content: text))
        metricsOverlay.recordTokenStart()
        isGenerating = true

        let currentStream = client.chatStream(model: model, messages: history)
        let metrics = metricsOverlay

        let genTask = Task<String, Never> {
            var localAccumulated = ""
            do {
                for try await chunk in currentStream {
                    guard !Task.isCancelled else { break }
                    for choice in chunk.choices {
                        if let deltaContent = choice.delta.content, !deltaContent.isEmpty {
                            print(deltaContent, terminator: "")
                            fflush(stdout)
                            localAccumulated += deltaContent
                            metrics.recordTokenReceived()
                            metrics.updateInFlight()
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    print("\n" + ANSIColor.colorize("Błąd generowania: \(error.localizedDescription)", color: .red))
                }
            }
            return localAccumulated
        }

        currentGenerationTask = genTask
        let accumulatedResponse = await genTask.value
        isGenerating = false
        currentGenerationTask = nil

        if !accumulatedResponse.isEmpty {
            history.append(ChatMessage(role: "assistant", content: accumulatedResponse))
            metricsOverlay.finish()
        }
        print()
    }
}
