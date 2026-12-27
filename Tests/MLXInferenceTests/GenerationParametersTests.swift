import Foundation
import Testing
@testable import MLXCore
@testable import MLXInference

@Suite("Generation Parameters & IPC Tests")
struct GenerationParametersTests {
    @Test func snakeCaseEncodingRoundTripAndSanitization() throws {
        let profile = ModelProfileRecord(
            modelId: "mlx-community/gemma-4-e2b-it-4bit",
            temperature: 0.65,
            topP: 0.95,
            topK: 64,
            minP: 0.05,
            xtcProbability: 0.1,
            xtcThreshold: 0.1,
            maxTokens: 1024,
            contextLength: 16384,
            repetitionPenalty: 1.08,
            repetitionContextSize: 32,
            presencePenalty: 0.25,
            frequencyPenalty: 0.15,
            seed: 777,
            stopSequences: ["<|eot|>"],
            kvBits: 4,
            kvGroupSize: 64,
            quantizedKVStart: 256,
            prefillStepSize: 4096,
            promptCachingEnabled: true,
            wiredMemoryLimitEnabled: true,
            numDraftTokens: 4,
            enableThinking: false
        )

        let params = GenerationParameters(profile: profile)
        let req = IPCRequest.generate(prompt: "hello", params: params)
        let data = try JSONEncoder().encode(req)
        let jsonString = try #require(String(data: data, encoding: .utf8))

        #expect(jsonString.contains("\"top_k\":64"))
        #expect(jsonString.contains("\"kv_bits\":4"))
        #expect(jsonString.contains("\"prefill_step_size\":4096"))
        #expect(jsonString.contains("\"prompt_caching_enabled\":true"))
        #expect(jsonString.contains("\"num_draft_tokens\":4"))
        #expect(jsonString.contains("\"enable_thinking\":false"))

        let decoded = try JSONDecoder().decode(IPCRequest.self, from: data)
        #expect(decoded.params?.topK == 64)
        #expect(decoded.params?.kvBits == 4)
        #expect(decoded.params?.seed == 777)
    }

    @Test func ipcResponseDecodesExtendedMetrics() throws {
        let json = """
        {
          "event": "done",
          "prompt_tokens": 120,
          "completion_tokens": 64,
          "prompt_eval_tps": 680.5,
          "generation_tps": 63.2,
          "peak_memory_bytes": 2730000000,
          "cached_prompt_tokens": 90,
          "accepted_draft_tokens": 18,
          "total_draft_tokens": 30
        }
        """
        let decoded = try JSONDecoder().decode(IPCResponse.self, from: Data(json.utf8))
        #expect(decoded.event == "done")
        #expect(decoded.promptEvalTps == 680.5)
        #expect(decoded.generationTps == 63.2)
        #expect(decoded.peakMemoryBytes == 2_730_000_000)
        #expect(decoded.cachedPromptTokens == 90)
        #expect(decoded.acceptedDraftTokens == 18)
        #expect(decoded.totalDraftTokens == 30)
    }
}
