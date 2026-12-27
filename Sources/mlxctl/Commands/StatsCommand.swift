import Foundation
import ArgumentParser

public struct StatsCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "stats",
        abstract: "Display telemetry analytics and token usage statistics."
    )

    @Flag(name: .long, help: "Show statistics for today only.")
    public var today: Bool = false

    @Option(name: .long, help: "Number of past days to include in statistics.")
    public var days: Int?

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
            let stats = try await client.getStats(days: days, today: today)

            print(ANSIColor.bold("=================================================="))
            print(ANSIColor.colorize("STATYSTYKI TELEMETRII MLX-STATION", color: .cyan, bold: true))
            if today {
                print(ANSIColor.dim("Zakres: Dzisiaj"))
            } else if let d = days {
                print(ANSIColor.dim("Zakres: Ostatnie \(d) dni"))
            } else {
                print(ANSIColor.dim("Zakres: Całkowita historia"))
            }
            print(ANSIColor.bold("=================================================="))

            // Token summary
            let promptFmt = formatNumber(stats.totalPromptTokens)
            let compFmt = formatNumber(stats.totalCompletionTokens)
            let totalFmt = formatNumber(stats.totalTokens)
            let reqFmt = formatNumber(stats.requestCount)
            let avgTPSFmt = String(format: "%.1f t/s", stats.averageTPS)

            print("Łączna liczba zapytań:     \(ANSIColor.bold(reqFmt))")
            print("Tokeny wejściowe (prompt): \(ANSIColor.bold(promptFmt))")
            print("Tokeny wyjściowe (comp):   \(ANSIColor.bold(compFmt))")
            print("Całkowity wolumen tokenów: \(ANSIColor.colorize(totalFmt, color: .green, bold: true))")
            print("Średnia przepustowość:     \(ANSIColor.bold(avgTPSFmt))")
            print()

            // Models breakdown
            if !stats.modelStats.isEmpty {
                print(ANSIColor.bold("Przepustowość modeli (TPS):"))
                let modelHeaders = ["MODEL", "ZAPYTANIA", "ŚR. TPS", "MAX TPS"]
                let modelRows = stats.modelStats.map { m in
                    [
                        m.modelId,
                        formatNumber(m.requestCount),
                        String(format: "%.1f t/s", m.averageTPS),
                        String(format: "%.1f t/s", m.maxTPS)
                    ]
                }
                print(TableRenderer.render(headers: modelHeaders, rows: modelRows))
            } else {
                print(ANSIColor.dim("Brak zarejestrowanych zapytań w wybranym okresie."))
            }
        } catch {
            print(ANSIColor.colorize("Błąd pobierania statystyk: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }

    private func formatNumber(_ num: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = " "
        return formatter.string(from: NSNumber(value: num)) ?? "\(num)"
    }
}
