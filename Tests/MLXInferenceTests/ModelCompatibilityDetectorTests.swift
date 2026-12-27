import Testing
import Foundation
@testable import MLXInference
@testable import MLXCore

@Suite("Model Compatibility Detector Tests")
struct ModelCompatibilityDetectorTests {

    @Test("Detect native models by identifier")
    func testNativeModelDetection() {
        let llama = ModelCompatibilityDetector.detectFromModelId("mlx-community/Llama-3.2-3B-Instruct-4bit")
        #expect(llama.isNativeSwiftSupported == true)
        #expect(llama.recommendedEngine == .nativeSwift)
        #expect(llama.modelType == "llama")

        let qwen = ModelCompatibilityDetector.detectFromModelId("mlx-community/Qwen2.5-Coder-7B-Instruct-4bit")
        #expect(qwen.isNativeSwiftSupported == true)
        #expect(qwen.recommendedEngine == .nativeSwift)

        let gemma2 = ModelCompatibilityDetector.detectFromModelId("mlx-community/gemma-2-2b-it-4bit")
        #expect(gemma2.isNativeSwiftSupported == true)
        #expect(gemma2.recommendedEngine == .nativeSwift)

        let gemma3 = ModelCompatibilityDetector.detectFromModelId("mlx-community/gemma-3-1b-it-4bit")
        #expect(gemma3.isNativeSwiftSupported == true)
        #expect(gemma3.recommendedEngine == .nativeSwift)
    }

    @Test("Detect Gemma 4 requiring Python MLX runtime")
    func testGemma4Detection() {
        let gemma4 = ModelCompatibilityDetector.detectFromModelId("mlx-community/gemma-4-e2b-it-4bit")
        #expect(gemma4.isNativeSwiftSupported == false)
        #expect(gemma4.recommendedEngine == .pythonMLX)
        #expect(gemma4.modelType == "gemma4")
    }

    @Test("Detect compatibility from directory with valid config.json")
    func testDirectoryDetectionNative() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let json = """
        {
            "model_type": "mistral",
            "architectures": ["MistralForCausalLM"]
        }
        """
        try json.write(to: configURL, atomically: true, encoding: .utf8)

        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: tempDir)
        #expect(compatibility.isNativeSwiftSupported == true)
        #expect(compatibility.recommendedEngine == .nativeSwift)
        #expect(compatibility.modelType == "mistral")
    }

    @Test("Detect compatibility from directory with gemma4 config.json")
    func testDirectoryDetectionGemma4() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let json = """
        {
            "model_type": "gemma4",
            "architectures": ["Gemma4ForCausalLM"]
        }
        """
        try json.write(to: configURL, atomically: true, encoding: .utf8)

        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: tempDir)
        #expect(compatibility.isNativeSwiftSupported == false)
        #expect(compatibility.recommendedEngine == .pythonMLX)
        #expect(compatibility.modelType == "gemma4")
    }

    @Test("Graceful handling when config.json is corrupted")
    func testCorruptedConfigHandling() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("qwen-broken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        try "{ invalid json content".write(to: configURL, atomically: true, encoding: .utf8)

        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: tempDir)
        #expect(compatibility.recommendedEngine == .nativeSwift)
    }

    @Test("Protection against oversized config files")
    func testOversizedConfigProtection() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        // Create file larger than 1 MB
        let largeData = Data(repeating: 0x20, count: 1024 * 1024 + 100)
        try largeData.write(to: configURL)

        let compatibility = ModelCompatibilityDetector.detectCompatibility(modelURL: tempDir)
        #expect(compatibility.isNativeSwiftSupported == false)
        #expect(compatibility.reason.contains("safety size limit"))
    }
}
