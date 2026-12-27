import Testing
import Foundation
@testable import MLXInference
@testable import MLXCore

@Suite("Native Engine Tests")
struct NativeEngineTests {

    @Test("SwiftTokenStreamer computes TTFT and rolling TPS")
    func testTokenStreamerMetrics() async throws {
        let streamer = SwiftTokenStreamer(windowSize: 5)

        // Process first token
        try await Task.sleep(nanoseconds: 10_000_000) // 10ms
        let token0 = streamer.processChunk("Hello", isFinished: false)

        #expect(token0.tokenIndex == 0)
        #expect(token0.isFirstToken == true)
        #expect(token0.text == "Hello")
        #expect(token0.ttftMs != nil)
        #expect(token0.ttftMs! >= 5.0)
        #expect(token0.isFinished == false)

        // Process second token
        try await Task.sleep(nanoseconds: 10_000_000)
        let token1 = streamer.processChunk(" world", isFinished: false)

        #expect(token1.tokenIndex == 1)
        #expect(token1.isFirstToken == false)
        #expect(token1.ttftMs == nil)
        #expect(token1.tps != nil)
        #expect(token1.tps! > 0)

        // Process multiple tokens
        for i in 2..<7 {
            try await Task.sleep(nanoseconds: 5_000_000)
            let token = streamer.processChunk(" token_\(i)", isFinished: false)
            #expect(token.tokenIndex == i)
            #expect(token.isFirstToken == false)
            #expect(token.tps != nil)
            #expect(token.tps! > 0)
        }

        // Final token
        let finalToken = streamer.processChunk("", isFinished: true)
        #expect(finalToken.isFinished == true)
        #expect(streamer.totalTokensProduced == 8)
    }

    @Test("MLXSwiftEngine initial state and lifecycle without model")
    func testEngineLifecycleState() async throws {
        let engine = MLXSwiftEngine()
        #expect(engine.engineType == .nativeSwift)
        #expect(await engine.status == .idle)

        // Generating without a loaded model should throw modelNotLoaded
        let params = GenerationParameters(maxTokens: 10)
        let stream = engine.generate(prompt: "Test", parameters: params)

        do {
            for try await _ in stream {
                Issue.record("Stream should not yield any tokens when model is not loaded")
            }
            Issue.record("Stream should throw an error")
        } catch let err as MLXStationError {
            #expect(err == .modelNotLoaded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await engine.status == .idle)

        // Aborting while idle should be safe
        await engine.abortGeneration()
        #expect(await engine.status == .idle)

        // Unloading while idle should be safe
        try await engine.unloadModel()
        #expect(await engine.status == .idle)
    }

    @Test("InferenceEngineFactory creates correct engine instances")
    func testEngineFactory() {
        let native = InferenceEngineFactory.createEngine(type: .nativeSwift)
        #expect(native.engineType == .nativeSwift)
        #expect(native is MLXSwiftEngine)

        let python = InferenceEngineFactory.createEngine(type: .pythonMLX)
        #expect(python.engineType == .pythonMLX)
        #expect(python is PythonMLXEngine)
    }
}
