import Testing
import Foundation
import MLXCore
import MLXInference

@Suite("LoRA Training Service Tests")
struct LoRATrainingServiceTests {

    @Test func testDatasetValidatorAcceptsChatAndCompletionsAndRejectsInvalid() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_lora_val_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        // 1. Valid chat dataset
        let chatDir = baseDir.appendingPathComponent("chat", isDirectory: true)
        try FileManager.default.createDirectory(at: chatDir, withIntermediateDirectories: true)
        let chatTrain = """
        {"messages":[{"role":"user","content":"Hi"},{"role":"assistant","content":"Hello!"}]}
        {"messages":[{"role":"user","content":"2+2"},{"role":"assistant","content":"4"}]}
        """
        try chatTrain.write(to: chatDir.appendingPathComponent("train.jsonl"), atomically: true, encoding: .utf8)
        let chatRes = LoRADatasetValidator.validateDatasetDirectory(chatDir)
        #expect(chatRes.isValid == true)
        #expect(chatRes.format == .chat)
        #expect(chatRes.trainLineCount == 2)
        #expect(chatRes.validLineCount == 0)

        // 2. Valid completions dataset with valid.jsonl
        let compDir = baseDir.appendingPathComponent("comp", isDirectory: true)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
        try "{\"prompt\":\"Q1\",\"completion\":\"A1\"}\n".write(
            to: compDir.appendingPathComponent("train.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        try "{\"prompt\":\"Q2\",\"completion\":\"A2\"}\n".write(
            to: compDir.appendingPathComponent("valid.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        let compRes = LoRADatasetValidator.validateDatasetDirectory(compDir)
        #expect(compRes.isValid == true)
        #expect(compRes.format == .completions)
        #expect(compRes.trainLineCount == 1)
        #expect(compRes.validLineCount == 1)

        // 3. Broken JSONL
        let badDir = baseDir.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try "{not valid json\n".write(
            to: badDir.appendingPathComponent("train.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        let badRes = LoRADatasetValidator.validateDatasetDirectory(badDir)
        #expect(badRes.isValid == false)
        #expect(!badRes.errors.isEmpty)

        // 4. Escaping symlink inside dataset directory
        let outsideFile = baseDir.appendingPathComponent("outside.jsonl")
        try "{\"text\":\"secret\"}\n".write(to: outsideFile, atomically: true, encoding: .utf8)
        let symDir = baseDir.appendingPathComponent("sym", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("train.jsonl"),
            withDestinationURL: outsideFile
        )
        let symRes = LoRADatasetValidator.validateDatasetDirectory(symDir)
        #expect(symRes.isValid == false)
        #expect(symRes.errors.contains { $0.lowercased().contains("symlink") })
    }

    @Test func testLogMetricParserParsesStandardAndKeyValueLines() {
        let trainLine = "Iter 10: Train loss 2.345, Learning Rate 1.000e-05, It/sec 1.23, Tokens/sec 456.7, Trained Tokens 1200, Peak mem 8.42 GB"
        let trainPoint = LoRALogMetricParser.parseLine(trainLine)
        #expect(trainPoint != nil)
        #expect(trainPoint?.iteration == 10)
        #expect(trainPoint?.trainLoss == 2.345)
        #expect(trainPoint?.tokensPerSec == 456.7)
        #expect(trainPoint?.peakMemoryGB == 8.42)

        let valLine = "Iter 50: Val loss 1.987, Val took 1.234s"
        let valPoint = LoRALogMetricParser.parseLine(valLine)
        #expect(valPoint != nil)
        #expect(valPoint?.iteration == 50)
        #expect(valPoint?.valLoss == 1.987)

        let kvLine = "iter=100 train_loss=1.25 val_loss=1.40 tokens_per_sec=310.2 peak_mem=6.1"
        let kvPoint = LoRALogMetricParser.parseLine(kvLine)
        #expect(kvPoint?.iteration == 100)
        #expect(kvPoint?.trainLoss == 1.25)
        #expect(kvPoint?.valLoss == 1.40)
        #expect(kvPoint?.tokensPerSec == 310.2)
        #expect(kvPoint?.peakMemoryGB == 6.1)

        #expect(LoRALogMetricParser.parseLine("Loading model weights...") == nil)
    }
}
