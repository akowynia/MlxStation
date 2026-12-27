import Foundation
import Testing
@testable import MLXCore

@Suite("Model Profile Repository Tests")
struct ModelProfileRepositoryTests {
    @Test func saveFetchUpdateAndDeleteProfile() async throws {
        let dbManager = try DatabaseManager(inMemory: true)
        let repo = ModelProfileRepository(databaseManager: dbManager)

        var profile = ModelProfileRecord(
            modelId: "mlx-community/gemma-4-e2b-it-4bit",
            preferredEngine: .pythonMLX,
            temperature: 0.85,
            topP: 0.92,
            topK: 64,
            minP: 0.05,
            maxTokens: 4096,
            contextLength: 32768,
            repetitionPenalty: 1.1,
            seed: 12345,
            stopSequences: ["<end_of_turn>", "<|eot|>"],
            systemPrompt: "Be concise.",
            kvBits: 8,
            kvGroupSize: 64,
            quantizedKVStart: 512,
            prefillStepSize: 2048,
            promptCachingEnabled: true,
            wiredMemoryLimitEnabled: true,
            warmupOnLoad: true,
            draftModelId: "mlx-community/draft-small",
            numDraftTokens: 4,
            enableThinking: false
        )

        try await repo.saveProfile(profile)
        let fetched = try await repo.getProfile(forModelId: "mlx-community/gemma-4-e2b-it-4bit")
        let unwrapped = try #require(fetched)
        #expect(unwrapped.preferredEngineOption == .pythonMLX)
        #expect(unwrapped.topK == 64)
        #expect(unwrapped.kvBits == 8)
        #expect(unwrapped.stopSequences == ["<end_of_turn>", "<|eot|>"])
        #expect(unwrapped.draftModelId == "mlx-community/draft-small")
        #expect(unwrapped.enableThinking == false)

        profile.applyPreset(.maxSpeed)
        try await repo.saveProfile(profile)
        let updated = try #require(try await repo.getProfile(forModelId: profile.modelId))
        #expect(updated.prefillStepSize == 4096)

        try await repo.deleteProfile(forModelId: profile.modelId)
        let afterDelete = try await repo.getProfile(forModelId: profile.modelId)
        #expect(afterDelete == nil)
    }

    @Test func sanitizeClampsExtremeAndInvalidValues() {
        let dirty = ModelProfileRecord(
            modelId: "test/model",
            temperature: 99.0,
            topP: -5.0,
            topK: -10,
            minP: 2.0,
            xtcProbability: 5.0,
            xtcThreshold: -1.0,
            maxTokens: 999999,
            contextLength: 100,
            repetitionPenalty: 10.0,
            repetitionContextSize: 9999,
            presencePenalty: 50.0,
            frequencyPenalty: -50.0,
            stopSequences: (0..<30).map { "stop_\($0)" },
            kvBits: 3,
            kvGroupSize: 99,
            prefillStepSize: 10,
            draftModelId: "test/model",
            numDraftTokens: 100
        )

        let clean = dirty.sanitized()
        #expect(clean.temperature == 2.0)
        #expect(clean.topP == 0.01)
        #expect(clean.topK == 0)
        #expect(clean.minP == 0.9)
        #expect(clean.xtcProbability == 1.0)
        #expect(clean.xtcThreshold == 0.0)
        #expect(clean.maxTokens == 32768)
        #expect(clean.contextLength == 512)
        #expect(clean.repetitionPenalty == 2.5)
        #expect(clean.repetitionContextSize == 512)
        #expect(clean.presencePenalty == 2.0)
        #expect(clean.frequencyPenalty == -2.0)
        #expect(clean.stopSequences.count == 16)
        #expect(clean.kvBits == 8)
        #expect(clean.kvGroupSize == 64)
        #expect(clean.prefillStepSize == 128)
        #expect(clean.draftModelId == nil)
        #expect(clean.numDraftTokens == 12)
    }

    @Test func importFromGenerationConfigReadsDiskDefaults() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gen_cfg_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let genConfig = """
        {
          "temperature": 1.0,
          "top_p": 0.95,
          "top_k": 64,
          "repetition_penalty": 1.05
        }
        """
        try genConfig.write(to: tempDir.appendingPathComponent("generation_config.json"), atomically: true, encoding: .utf8)

        let imported = try #require(ModelProfileRecord.fromGenerationConfig(at: tempDir, modelId: "test/gemma4"))
        #expect(imported.temperature == 1.0)
        #expect(imported.topP == 0.95)
        #expect(imported.topK == 64)
        #expect(imported.repetitionPenalty == 1.05)
    }
}
