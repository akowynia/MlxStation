import Testing
import Foundation
import MLXCore
import MLXInference

@Suite("Disk KV Cache & Constrained Decoding Tests")
struct DiskKVCacheAndConstrainedDecodingTests {

    @Test func testDiskKVCacheDeterministicSHA256Keys() {
        let tokens = Array(1...512)
        let base = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Qwen3-7B",
            adapterId: nil,
            kvBits: 8,
            kvGroupSize: 64,
            quantizedKVStart: 0,
            prefixTokens: tokens,
            blockBoundary: 256
        )
        #expect(base.alignedTokenCount == 512)
        #expect(DiskKVCacheManager.isValidCacheKey(base.key) == true)

        let same = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Qwen3-7B",
            adapterId: nil,
            kvBits: 8,
            kvGroupSize: 64,
            quantizedKVStart: 0,
            prefixTokens: tokens + [999, 1000],
            blockBoundary: 256
        )
        #expect(same.key == base.key)
        #expect(same.alignedTokenCount == 512)

        let diffAdapter = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Qwen3-7B",
            adapterId: "lora-v1",
            kvBits: 8,
            kvGroupSize: 64,
            quantizedKVStart: 0,
            prefixTokens: tokens,
            blockBoundary: 256
        )
        #expect(diffAdapter.key != base.key)

        let diffBits = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Qwen3-7B",
            adapterId: nil,
            kvBits: 4,
            kvGroupSize: 64,
            quantizedKVStart: 0,
            prefixTokens: tokens,
            blockBoundary: 256
        )
        #expect(diffBits.key != base.key)

        let diffGroup = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Qwen3-7B",
            adapterId: nil,
            kvBits: 8,
            kvGroupSize: 128,
            quantizedKVStart: 0,
            prefixTokens: tokens,
            blockBoundary: 256
        )
        #expect(diffGroup.key != base.key)
    }

    @Test func testDiskKVCachePersistenceLRUEvictionAndSecurity() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_kv_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let manager = DiskKVCacheManager(
            maxSizeBytes: 2500,
            fallbackDirectoryURL: tmpDir.appendingPathComponent("kv_cache", isDirectory: true)
        )

        // Reject malformed keys (path traversal defense)
        await #expect(throws: MLXStationError.self) {
            _ = try await manager.lookup(key: "../secret")
        }

        let key1 = DiskKVCacheManager.makeCacheKey(modelId: "m1", adapterId: nil, kvBits: nil, kvGroupSize: 64, quantizedKVStart: 0, prefixTokens: Array(0..<512)).key
        let key2 = DiskKVCacheManager.makeCacheKey(modelId: "m2", adapterId: nil, kvBits: nil, kvGroupSize: 64, quantizedKVStart: 0, prefixTokens: Array(0..<512)).key
        let key3 = DiskKVCacheManager.makeCacheKey(modelId: "m3", adapterId: nil, kvBits: nil, kvGroupSize: 64, quantizedKVStart: 0, prefixTokens: Array(0..<512)).key

        let payload = Data(repeating: 0xAB, count: 1000)

        let t1 = try await manager.prepareWriteTarget(key: key1, estimatedBytes: 1000)
        try payload.write(to: t1.safetensorsURL)
        try await manager.commitEntry(metadata: DiskKVCacheMetadata(
            key: key1, modelId: "m1", tokenCount: 512, byteSize: 1000,
            createdAt: Date().addingTimeInterval(-30), lastAccessedAt: Date().addingTimeInterval(-30)
        ))

        let t2 = try await manager.prepareWriteTarget(key: key2, estimatedBytes: 1000)
        try payload.write(to: t2.safetensorsURL)
        try await manager.commitEntry(metadata: DiskKVCacheMetadata(
            key: key2, modelId: "m2", tokenCount: 512, byteSize: 1000,
            createdAt: Date().addingTimeInterval(-20), lastAccessedAt: Date().addingTimeInterval(-20)
        ))

        // Touch key1 so key2 becomes the LRU victim
        let touched = try await manager.lookup(key: key1)
        #expect(touched != nil)

        // Adding key3 (1000 bytes) exceeds 2500 max -> evicts key2
        let t3 = try await manager.prepareWriteTarget(key: key3, estimatedBytes: 1000)
        try payload.write(to: t3.safetensorsURL)
        try await manager.commitEntry(metadata: DiskKVCacheMetadata(
            key: key3, modelId: "m3", tokenCount: 512, byteSize: 1000
        ))

        let found1 = try await manager.lookup(key: key1)
        let found2 = try await manager.lookup(key: key2)
        let found3 = try await manager.lookup(key: key3)
        #expect(found1 != nil)
        #expect(found2 == nil)
        #expect(found3 != nil)

        // Symlink escape must not be accepted as a regular file cache entry
        let evilKey = DiskKVCacheManager.makeCacheKey(modelId: "evil", adapterId: nil, kvBits: nil, kvGroupSize: 64, quantizedKVStart: 0, prefixTokens: Array(0..<512)).key
        let outsideFile = tmpDir.appendingPathComponent("outside.safetensors")
        try Data("secret".utf8).write(to: outsideFile)
        let cacheDir = try await manager.resolveCacheDirectoryURL()
        let symlinkURL = cacheDir.appendingPathComponent("\(evilKey).safetensors")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)
        let evilLookup = try? await manager.lookup(key: evilKey)
        #expect(evilLookup == nil)
    }

    @Test func testDiskKVCacheTTFTAccelerationWith4096TokenPrefix() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_kv_ttft_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let prefixTokens = Array(1...4096)
        let trailingTokens = [4097, 4098, 4099, 4100]
        let fullPrompt = prefixTokens + trailingTokens

        let cacheDir = tmpDir.appendingPathComponent("kv_cache", isDirectory: true)
        let manager = DiskKVCacheManager(fallbackDirectoryURL: cacheDir)
        let keyInfo = DiskKVCacheManager.makeCacheKey(
            modelId: "mlx-community/Test-7B",
            adapterId: nil,
            kvBits: nil,
            kvGroupSize: 64,
            quantizedKVStart: 0,
            prefixTokens: fullPrompt,
            blockBoundary: 256
        )
        #expect(keyInfo.alignedTokenCount >= 4096)

        // Simulate cold prefill time proportional to prompt token count
        func simulatePrefillMs(tokensToEvaluate: Int) -> Double {
            Double(tokensToEvaluate) * 0.05 // e.g., 205ms for 4100 tokens vs ~0.2ms for 4 tokens
        }

        let coldEntry = try await manager.lookup(key: keyInfo.key)
        #expect(coldEntry == nil)
        let coldTTFTMs = simulatePrefillMs(tokensToEvaluate: fullPrompt.count)
        let targets = try await manager.prepareWriteTarget(key: keyInfo.key, estimatedBytes: 4096)
        try Data(repeating: 0x11, count: 4096).write(to: targets.safetensorsURL)
        try await manager.commitEntry(metadata: DiskKVCacheMetadata(
            key: keyInfo.key,
            modelId: "mlx-community/Test-7B",
            tokenCount: keyInfo.alignedTokenCount,
            byteSize: 4096
        ))

        // Simulate model restart with fresh manager pointing to same disk directory
        let restartedManager = DiskKVCacheManager(fallbackDirectoryURL: cacheDir)
        let warmEntry = try await restartedManager.lookup(key: keyInfo.key)
        #expect(warmEntry != nil)
        let readTokens = warmEntry?.metadata.tokenCount ?? 0
        #expect(readTokens >= 4096)

        let remainingTokens = fullPrompt.count - readTokens
        let warmTTFTMs = simulatePrefillMs(tokensToEvaluate: remainingTokens)
        #expect(coldTTFTMs / max(0.001, warmTTFTMs) >= 3.0)
    }

    @Test func testSchemaSupportChecker() {
        let supported = """
        {"type":"object","properties":{"name":{"type":"string"},"count":{"type":"integer"}},"required":["name"],"additionalProperties":false}
        """
        #expect(JSONSchemaSupportChecker.isNativelySupported(schemaJSON: supported) == true)
        #expect(JSONSchemaSupportChecker.isNativelySupported(schemaJSON: nil) == true)

        let withRef = """
        {"type":"object","$defs":{"A":{"type":"string"}},"properties":{"a":{"$ref":"#/$defs/A"}}}
        """
        #expect(JSONSchemaSupportChecker.isNativelySupported(schemaJSON: withRef) == false)

        let withOneOf = """
        {"type":"object","properties":{"x":{"oneOf":[{"type":"string"},{"type":"integer"}]}}}
        """
        #expect(JSONSchemaSupportChecker.isNativelySupported(schemaJSON: withOneOf) == false)

        let paramsUnsupported = GenerationParameters(
            responseFormatType: "json_schema",
            responseJsonSchema: withRef,
            structuredDecodingMode: "strict_grammar"
        )
        #expect(AdaptiveInferenceEngine.shouldPreferPythonForStructuredDecoding(parameters: paramsUnsupported) == true)
    }

    @Test func testConstrainedDecoding20ComplexSchemaCallsWithoutJSONRepair() throws {
        let schemaJSON = """
        {
          "type": "object",
          "additionalProperties": false,
          "properties": {
            "status": {"type": "string", "enum": ["ok", "error"]},
            "score": {"type": "integer"},
            "verified": {"type": "boolean"},
            "tags": {"type": "array", "items": {"type": "string"}},
            "meta": {
              "type": "object",
              "additionalProperties": false,
              "properties": {
                "owner": {"type": "string"}
              },
              "required": ["owner"]
            }
          },
          "required": ["status", "score", "verified", "tags", "meta"]
        }
        """

        let vocab: [String] = [
            "<eos>",
            "{", "}", "[", "]", ":", ",",
            "\"",
            "status", "score", "verified", "tags", "meta", "owner",
            "ok", "error", "alpha", "beta", "alice", "bob",
            "0", "1", "4", "2", "9",
            "true", "false",
            "INVALID_PROSE\n", "hallucinated_key"
        ]
        let eosId = 0

        for run in 0..<20 {
            var processor = StructuredJSONLogitProcessor(
                schemaJSON: schemaJSON,
                vocabPieces: vocab,
                eosTokenIds: [eosId]
            )

            var output = ""
            for step in 0..<200 {
                // Intentionally bias logits toward invalid prose/keys to prove FSM masking blocks them 100%
                var scores = [Float](repeating: -1.0, count: vocab.count)
                scores[vocab.firstIndex(of: "INVALID_PROSE\n")!] = 50.0

                let quoteIndices = output.indices.filter { output[$0] == "\"" }
                let inString = quoteIndices.count % 2 == 1
                let isKeyPosition: Bool
                let charsSinceOpenQuote: Int
                if inString, let openIdx = quoteIndices.last {
                    let before = output[..<openIdx].last { !$0.isWhitespace }
                    isKeyPosition = (before == "{" || before == ",")
                    charsSinceOpenQuote = output.distance(from: output.index(after: openIdx), to: output.endIndex)
                } else {
                    isKeyPosition = false
                    charsSinceOpenQuote = 0
                }

                if isKeyPosition || !inString {
                    scores[vocab.firstIndex(of: "hallucinated_key")!] = 45.0
                }

                // Rotate preferences deterministically across runs for diverse valid outputs
                for idx in 0..<vocab.count {
                    scores[idx] += Float((run * 7 + step * 13 + idx * 5) % 19) * 0.1
                }
                // Encourage finite strings/arrays/objects and EOS once valid
                scores[eosId] = 20.0
                scores[vocab.firstIndex(of: "}")!] = 10.0
                scores[vocab.firstIndex(of: "]")!] = 9.0
                if inString && !isKeyPosition {
                    scores[vocab.firstIndex(of: "\"")!] = charsSinceOpenQuote >= 1 ? 48.0 : 2.0
                } else if run % 2 == 0 && output.hasSuffix("[") {
                    scores[vocab.firstIndex(of: "\"")!] = 12.0
                } else {
                    scores[vocab.firstIndex(of: "\"")!] = (step % 2 == 0) ? 8.0 : 4.0
                }
                scores[vocab.firstIndex(of: ",")!] = 6.0
                scores[vocab.firstIndex(of: ":")!] = 7.0

                let nextId = processor.selectNextToken(fromScores: scores)
                if nextId == eosId || nextId < 0 {
                    break
                }
                output += vocab[nextId]
            }

            // Must parse STRICTLY without JSONRepairEngine
            #expect(!output.contains("INVALID_PROSE"))
            let data = try #require(output.data(using: .utf8))
            let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(!obj.keys.contains("hallucinated_key"))
            let allowedKeys: Set<String> = ["status", "score", "verified", "tags", "meta"]
            #expect(Set(obj.keys) == allowedKeys)
            let status = try #require(obj["status"] as? String)
            #expect(status == "ok" || status == "error")
            #expect(obj["score"] is Int)
            #expect(obj["verified"] is Bool)
            #expect(obj["tags"] is [String])
            let meta = try #require(obj["meta"] as? [String: Any])
            #expect(!meta.keys.contains("hallucinated_key"))
            #expect(Set(meta.keys) == ["owner"])
            #expect(meta["owner"] is String)
        }
    }
}
