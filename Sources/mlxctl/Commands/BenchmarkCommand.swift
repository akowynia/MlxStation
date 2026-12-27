import Foundation
import ArgumentParser

public struct BenchmarkCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "benchmark",
        abstract: "Run performance benchmarks on installed MLX models or list recent benchmark statistics."
    )

    @Argument(help: "Model ID to benchmark (omit when using --list).")
    public var model: String?

    @Option(name: .long, help: "Benchmark suite: quick_speed, prefill_stress, multi_turn_cache, coding, sustained.")
    public var suite: String = "quick_speed"

    @Option(name: .long, help: "Number of iterations (1-5).")
    public var iterations: Int = 2

    @Option(name: .long, help: "Maximum tokens to generate per iteration.")
    public var maxTokens: Int = 128

    @Flag(name: .long, help: "List stored benchmark results instead of running a new benchmark.")
    public var list: Bool = false

    @Option(name: .long, help: "Daemon host address.")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func run() async throws {
        let resolvedHost = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: resolvedHost)
        try await client.ensureDaemonRunning()

        let results: [DaemonAPIClient.BenchmarkSummaryDTO]
        if list || model == nil {
            results = try await client.listBenchmarks(model: model)
        } else if let targetModel = model {
            print("Running benchmark '\(suite)' for \(targetModel) (\(iterations) iterations)...")
            results = try await client.runBenchmark(
                model: targetModel,
                suite: suite,
                iterations: min(max(iterations, 1), 5),
                maxTokens: min(max(maxTokens, 1), 8192)
            )
        } else {
            results = []
        }

        if results.isEmpty {
            print("No benchmark results found.")
            return
        }

        let rows: [[String]] = results.map { r in
            let ramGB = String(format: "%.2f GB", Double(r.peak_memory_bytes) / (1024.0 * 1024.0 * 1024.0))
            let est = r.llmfit_estimated_tps.map { String(format: "%.1f", $0) } ?? "-"
            return [
                r.model_id,
                r.engine_type,
                String(format: "%.1f", r.generation_tps),
                String(format: "%.0f ms", r.ttft_ms),
                String(format: "%.1f", r.prompt_eval_tps),
                ramGB,
                est,
                r.status
            ]
        }

        let table = TableRenderer.render(
            headers: ["Model", "Engine", "Decode TPS", "TTFT", "Prefill TPS", "Peak RAM", "Est. (llmfit)", "Status"],
            rows: rows
        )
        print(table)
    }
}
