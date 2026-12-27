import Testing
import Foundation
@testable import MLXStationApp

@Suite("Advanced Management & Diagnostics Tests")
struct AdvancedManagementTests {

    @Test("LogManager records messages and calculates error count")
    func testLogManager() {
        let logger = LogManager(maxEntries: 10)
        logger.info("Server started", subsystem: "Server")
        logger.warning("High memory usage", subsystem: "Inference")
        logger.error("Failed to load model", subsystem: "Inference")

        #expect(logger.entries.count == 3)
        #expect(logger.errorCount == 1)

        let exported = logger.exportText()
        #expect(exported.contains("[INFO]"))
        #expect(exported.contains("[WARN]"))
        #expect(exported.contains("[ERROR]"))
        #expect(exported.contains("Failed to load model"))

        logger.clear()
        #expect(logger.entries.isEmpty)
        #expect(logger.errorCount == 0)
    }

    @Test("ModelDownloadState tracks download counts and history items")
    func testDownloadStateTracking() {
        let state = ModelDownloadState()
        let modelId = "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit"

        #expect(state.downloadCount(for: modelId) == 0)

        state.recordDownloadStarted(modelId: modelId, totalBytes: 4_000_000_000)
        #expect(state.downloadCount(for: modelId) == 1)
        #expect(state.history.count == 1)
        #expect(state.history.first?.status == .inProgress)

        state.markCompleted(modelId: modelId)
        #expect(state.history.first?.status == .completed)

        state.recordDownloadStarted(modelId: modelId, totalBytes: 4_000_000_000)
        #expect(state.downloadCount(for: modelId) == 2)
        #expect(state.history.count == 2)

        state.markCancelled(modelId: modelId)
        #expect(state.history.first?.status == .cancelled)

        state.clearHistory()
        #expect(state.history.isEmpty)
        #expect(state.downloadCount(for: modelId) == 2)
    }

    @Test("OllamaScanner maps known models to appropriate MLX community identifiers")
    func testOllamaMapping() {
        let qwen = OllamaScanner.mapToMLX(baseName: "qwen2.5-coder", tag: "7b")
        #expect(qwen == "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit")

        let llama = OllamaScanner.mapToMLX(baseName: "llama3.2", tag: "3b")
        #expect(llama == "mlx-community/Llama-3.2-3B-Instruct-4bit")

        let deepseek = OllamaScanner.mapToMLX(baseName: "deepseek-r1", tag: "14b")
        #expect(deepseek == "mlx-community/DeepSeek-R1-Distill-Qwen-14B-4bit")

        let gemma = OllamaScanner.mapToMLX(baseName: "gemma2", tag: "9b")
        #expect(gemma == "mlx-community/gemma-2-9b-it-4bit")
    }

    @Test("AppLanguage provides correct locales and display names")
    func testAppLanguage() {
        #expect(AppLanguage.english.locale.identifier == "en")
        #expect(AppLanguage.polish.locale.identifier == "pl")
        #expect(AppLanguage.english.displayName == "English")
        #expect(AppLanguage.polish.displayName == "Polski")
    }
}
