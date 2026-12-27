import Foundation
import MLX
import MLXLinalg
import MLXEmbedders
import MLXCore

public struct EmbeddingVectorResult: Sendable, Equatable {
    public let embeddings: [[Float]]
    public let promptTokens: Int

    public init(embeddings: [[Float]], promptTokens: Int) {
        self.embeddings = embeddings
        self.promptTokens = promptTokens
    }
}

public protocol EmbeddingEngine: Sendable {
    var currentModelId: String? { get async }
    func loadModel(from localURL: URL, modelId: String) async throws
    func embed(texts: [String], modelURL: URL, modelId: String) async throws -> EmbeddingVectorResult
    func unloadModel() async
}

/// Dedicated native Swift embedding engine keeping an embedding model loaded independently of the main chat LLM slot.
public actor MLXSwiftEmbeddingEngine: EmbeddingEngine {
    public static let maxBatchSize = 256

    private var loadedContainer: MLXEmbedders.ModelContainer?
    private var loadedModelId: String?

    public init() {}

    public var currentModelId: String? {
        loadedModelId
    }

    public func loadModel(from localURL: URL, modelId: String) async throws {
        if loadedModelId == modelId && loadedContainer != nil {
            return
        }
        unloadModel()

        let embConfig = MLXEmbedders.ModelConfiguration(directory: localURL)
        let container = try await MLXEmbedders.loadModelContainer(configuration: embConfig)
        self.loadedContainer = container
        self.loadedModelId = modelId
    }

    public func unloadModel() {
        loadedContainer = nil
        loadedModelId = nil
        MLX.GPU.clearCache()
    }

    public func embed(texts: [String], modelURL: URL, modelId: String) async throws -> EmbeddingVectorResult {
        guard !texts.isEmpty else {
            throw MLXStationError.invalidState("Embedding input cannot be empty")
        }
        guard texts.count <= Self.maxBatchSize else {
            throw MLXStationError.invalidState("Embedding batch size exceeds limit of \(Self.maxBatchSize)")
        }

        if loadedModelId != modelId || loadedContainer == nil {
            try await loadModel(from: modelURL, modelId: modelId)
        }

        guard let container = loadedContainer else {
            throw MLXStationError.modelNotLoaded
        }

        return try await container.perform { model, tokenizer, pooler in
            let encoded = texts.map { text in
                let tokens = tokenizer.encode(text: text, addSpecialTokens: true)
                return tokens.isEmpty ? [tokenizer.eosTokenId ?? 0] : tokens
            }

            let totalPromptTokens = encoded.reduce(0) { $0 + $1.count }
            let padTokenId = tokenizer.eosTokenId ?? 0
            let maxLength = max(1, encoded.map(\.count).max() ?? 1)

            var inputRows: [MLXArray] = []
            var maskRows: [MLXArray] = []
            for tokens in encoded {
                let padCount = maxLength - tokens.count
                let paddedTokens = padCount > 0 ? (tokens + Array(repeating: padTokenId, count: padCount)) : tokens
                let maskValues = Array(repeating: Int32(1), count: tokens.count)
                    + (padCount > 0 ? Array(repeating: Int32(0), count: padCount) : [])
                inputRows.append(MLXArray(paddedTokens.map { Int32($0) }))
                maskRows.append(MLXArray(maskValues))
            }

            let inputIds = stacked(inputRows)
            let mask = stacked(maskRows).asType(.float32)
            let tokenTypeIds = MLXArray.zeros(like: inputIds)

            let modelOutput = model(
                inputIds,
                positionIds: nil,
                tokenTypeIds: tokenTypeIds,
                attentionMask: mask
            )

            var pooled = pooler(modelOutput, mask: mask, normalize: true, applyLayerNorm: false)
            if pooled.ndim == 3 {
                // Default to mean pooling over sequence length when no explicit 1_Pooling config exists
                let expandedMask = mask.expandedDimensions(axes: [-1])
                let maskSum = MLX.maximum(sum(expandedMask, axis: 1), MLXArray(Float(1e-9)))
                let meanPooled = sum(pooled * expandedMask, axis: 1) / maskSum
                let norms = MLX.maximum(MLXLinalg.norm(meanPooled, axis: -1, keepDims: true), MLXArray(Float(1e-12)))
                pooled = meanPooled / norms
            }

            MLX.eval(pooled)

            var vectors: [[Float]] = []
            let batchCount = pooled.dim(0)
            for idx in 0..<batchCount {
                vectors.append(pooled[idx].asArray(Float.self))
            }

            return EmbeddingVectorResult(embeddings: vectors, promptTokens: totalPromptTokens)
        }
    }
}
