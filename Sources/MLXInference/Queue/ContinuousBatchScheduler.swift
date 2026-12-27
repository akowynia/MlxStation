import Foundation
import MLXCore

public actor ContinuousBatchScheduler {
    public struct BatchGenerationRequest: Sendable {
        public let requestId: String
        public let modelId: String
        public let prompt: String
        public let hasImages: Bool
        public let streamProducer: @Sendable () async throws -> [GenerationToken]

        public init(
            requestId: String,
            modelId: String,
            prompt: String,
            hasImages: Bool = false,
            streamProducer: @escaping @Sendable () async throws -> [GenerationToken]
        ) {
            self.requestId = requestId
            self.modelId = modelId
            self.prompt = prompt
            self.hasImages = hasImages
            self.streamProducer = streamProducer
        }
    }

    private static let unsupportedModelKeywords: [String] = [
        "vlm", "vision", "llava", "pixtral", "paligemma", "qwen2-vl", "qwen2.5-vl", "gemma-3"
    ]

    public init() {}

    /// Returns `false` for multimodal / VLM requests or architectures that must fall back to sequential execution.
    public static func supportsContinuousBatching(modelId: String, hasImages: Bool) -> Bool {
        if hasImages { return false }
        let lower = modelId.lowercased()
        return !unsupportedModelKeywords.contains { lower.contains($0) }
    }

    /// Executes multiple requests targeting the same model using concurrent batch slots
    /// (or sequential fallback when VLM/unsupported). Output tokens are strictly isolated per `requestId`.
    public func runConcurrentBatch(
        requests: [BatchGenerationRequest],
        maxConcurrent: Int = 4,
        onToken: (@Sendable (String, GenerationToken) async -> Void)? = nil
    ) async throws -> [String: [GenerationToken]] {
        guard !requests.isEmpty else { return [:] }

        let allBatchable = requests.allSatisfy {
            Self.supportsContinuousBatching(modelId: $0.modelId, hasImages: $0.hasImages)
        }
        let firstModel = requests[0].modelId
        let sameModel = requests.allSatisfy { $0.modelId == firstModel }
        let effectiveLimit = (allBatchable && sameModel) ? max(1, maxConcurrent) : 1

        let queue = InferenceRequestQueue(maxQueueSize: max(32, requests.count), maxConcurrentRequests: effectiveLimit)

        return try await withThrowingTaskGroup(of: (String, [GenerationToken]).self) { group in
            for req in requests {
                group.addTask {
                    let allowBatch = Self.supportsContinuousBatching(modelId: req.modelId, hasImages: req.hasImages)
                    let ticket = try await queue.acquire(modelId: req.modelId, allowBatching: allowBatch)
                    do {
                        let tokens = try await req.streamProducer()
                        if let onToken {
                            for token in tokens {
                                await onToken(req.requestId, token)
                            }
                        }
                        await queue.release(ticket)
                        return (req.requestId, tokens)
                    } catch {
                        await queue.release(ticket)
                        throw error
                    }
                }
            }

            var results: [String: [GenerationToken]] = [:]
            results.reserveCapacity(requests.count)
            for try await (requestId, tokens) in group {
                results[requestId] = tokens
            }
            return results
        }
    }
}
