import Testing
import Foundation
import MLXCore
import MLXInference

@Suite("Continuous Batching Tests")
struct ContinuousBatchingTests {

    @Test func testFourConcurrentStreamsNoInterleavingAndHigherThroughput() async throws {
        let scheduler = ContinuousBatchScheduler()
        let tokensPerRequest = 16
        let stepDelayNs: UInt64 = 4_000_000 // 4 ms per request decode

        func makeRequests() -> [ContinuousBatchScheduler.BatchGenerationRequest] {
            (0..<4).map { reqIdx in
                let rid = "req-\(reqIdx)"
                return ContinuousBatchScheduler.BatchGenerationRequest(
                    requestId: rid,
                    modelId: "mlx-community/Qwen3-8B-4bit",
                    prompt: "Prompt \(reqIdx)",
                    hasImages: false,
                    streamProducer: {
                        var emitted: [GenerationToken] = []
                        emitted.reserveCapacity(tokensPerRequest)
                        for tokIdx in 0..<tokensPerRequest {
                            try await Task.sleep(nanoseconds: stepDelayNs)
                            emitted.append(GenerationToken(
                                text: "\(rid)_tok\(tokIdx)",
                                tokenIndex: tokIdx,
                                isFirstToken: tokIdx == 0,
                                isFinished: tokIdx == tokensPerRequest - 1
                            ))
                        }
                        return emitted
                    }
                )
            }
        }

        // Sequential baseline (maxConcurrent = 1)
        let seqStart = ContinuousClock.now
        let seqResults = try await scheduler.runConcurrentBatch(requests: makeRequests(), maxConcurrent: 1)
        let seqDuration = seqStart.duration(to: .now)
        let seqSeconds = Double(seqDuration.components.seconds) + Double(seqDuration.components.attoseconds) / 1e18

        // Batched execution (maxConcurrent = 4)
        let batchStart = ContinuousClock.now
        let batchResults = try await scheduler.runConcurrentBatch(requests: makeRequests(), maxConcurrent: 4)
        let batchDuration = batchStart.duration(to: .now)
        let batchSeconds = Double(batchDuration.components.seconds) + Double(batchDuration.components.attoseconds) / 1e18

        let totalTokens = Double(4 * tokensPerRequest)
        let seqTps = totalTokens / max(0.001, seqSeconds)
        let batchTps = totalTokens / max(0.001, batchSeconds)

        #expect(seqResults.count == 4)
        #expect(batchResults.count == 4)

        // Verify ZERO token interleaving per stream
        for reqIdx in 0..<4 {
            let rid = "req-\(reqIdx)"
            let tokens = try #require(batchResults[rid])
            #expect(tokens.count == tokensPerRequest)
            for (tokIdx, tok) in tokens.enumerated() {
                #expect(tok.text == "\(rid)_tok\(tokIdx)")
            }
        }

        // Aggregate throughput of concurrent batching MUST beat sequential execution
        #expect(batchTps > seqTps * 1.5)
    }

    @Test func testVLMSafeSequentialFallbackDetection() {
        #expect(ContinuousBatchScheduler.supportsContinuousBatching(modelId: "mlx-community/Qwen3-8B-4bit", hasImages: false) == true)
        #expect(ContinuousBatchScheduler.supportsContinuousBatching(modelId: "mlx-community/Qwen3-8B-4bit", hasImages: true) == false)
        #expect(ContinuousBatchScheduler.supportsContinuousBatching(modelId: "mlx-community/Qwen2.5-VL-7B-4bit", hasImages: false) == false)
        #expect(ContinuousBatchScheduler.supportsContinuousBatching(modelId: "mlx-community/gemma-3-4b-it", hasImages: false) == false)
    }
}
