import Foundation
import Testing
@testable import MLXCore

@Suite("Benchmark Repository Tests")
struct BenchmarkRepositoryTests {
    @Test func saveFetchCalibrationAndCascadeDelete() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let repo = BenchmarkRepository(databaseManager: dbManager)

        let run = BenchmarkRunRecord(
            name: "M4 Speed Suite",
            suiteType: .quickSpeed,
            promptText: "Explain unified memory",
            iterations: 3,
            maxTokens: 128,
            hardwareSummary: "Apple M4"
        )
        try await repo.saveRun(run)

        let r1 = BenchmarkResultRecord(
            runId: run.id,
            modelId: "mlx-community/gemma-4-e2b-it-4bit",
            engineType: "python_mlx",
            profileLabel: "Optimized",
            loadTimeMs: 1200,
            ttftMs: 140,
            ttftMinMs: 120,
            ttftMaxMs: 165,
            promptTokens: 64,
            promptEvalTps: 450,
            completionTokens: 128,
            generationTps: 62.5,
            generationTpsP95: 64.0,
            generationTpsStddev: 1.2,
            endToEndTps: 58.0,
            interTokenLatencyMs: 16.0,
            interTokenLatencyP95Ms: 17.5,
            peakMemoryBytes: 2_900_000_000,
            cachedPromptTokens: 32,
            llmfitEstimatedTps: 50.0,
            llmfitFitTier: "perfect",
            status: .completed
        )
        try await repo.saveResult(r1)

        let fetched = try await repo.fetchResults(forRunId: run.id)
        #expect(fetched.count == 1)
        #expect(fetched.first?.generationTps == 62.5)

        let latestTps = try await repo.latestMeasuredTPS(forModelId: "mlx-community/gemma-4-e2b-it-4bit")
        #expect(latestTps == 62.5)

        let cal = try await repo.calibrationFactor()
        #expect(abs(cal - 1.25) < 0.01)

        try await repo.deleteRun(id: run.id)
        let afterDelete = try await repo.fetchAllResults()
        #expect(afterDelete.isEmpty)
    }

    @Test func csvExportProtectsAgainstFormulaInjection() {
        let malicious = BenchmarkResultRecord(
            runId: "run-1",
            modelId: "=CMD('calc')",
            engineType: "+1+1",
            profileLabel: "@SUM(A1:A2)",
            generationTps: 42.0,
            status: .failed,
            errorMessage: "-dangerous, \"quoted\""
        )

        let csv = BenchmarkExportFormatter.exportCSV(results: [malicious])
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines[1].contains("'=CMD('calc')"))
        #expect(lines[1].contains("'+1+1"))
        #expect(lines[1].contains("'@SUM(A1:A2)"))
        #expect(lines[1].contains("\"'-dangerous, \"\"quoted\"\"\""))
    }
}
