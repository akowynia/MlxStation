import Foundation
import Testing
@testable import MLXCore

@Suite("Model Lifecycle Manager Tests")
struct ModelLifecycleManagerTests {
    @Test func stateTransitions() async throws {
        let manager = ModelLifecycleManager(keepAliveDuration: 60)
        let initialState = await manager.state
        #expect(initialState == .unloaded)

        await manager.beginLoading(modelId: "test-model")
        let loadingState = await manager.state
        #expect(loadingState == .loading(progress: 0.0))

        await manager.updateLoadingProgress(0.5)
        let progressState = await manager.state
        #expect(progressState == .loading(progress: 0.5))

        await manager.finishLoading(modelId: "test-model")
        let readyState = await manager.state
        if case .ready(let modelId, _) = readyState {
            #expect(modelId == "test-model")
        } else {
            Issue.record("Expected ready state, got \(readyState)")
        }

        try await manager.beginInference()
        let generatingState = await manager.state
        #expect(generatingState == .generating)

        await manager.finishInference()
        let postInferenceState = await manager.state
        if case .ready(let modelId, _) = postInferenceState {
            #expect(modelId == "test-model")
        } else {
            Issue.record("Expected ready state after inference, got \(postInferenceState)")
        }
    }

    @Test func idleTimeoutTriggersUnload() async throws {
        let manager = ModelLifecycleManager(keepAliveDuration: 0.2)
        let stream = AsyncStream<String> { continuation in
            Task {
                await manager.setOnUnloadRequired { unloadedModelId in
                    continuation.yield(unloadedModelId)
                    continuation.finish()
                }
                await manager.finishLoading(modelId: "timed-out-model")
            }
        }

        var unloaded: String?
        for await id in stream {
            unloaded = id
        }

        #expect(unloaded == "timed-out-model")

        try await Task.sleep(nanoseconds: 50_000_000)
        let finalState = await manager.state
        #expect(finalState == .unloaded)
        let currentId = await manager.currentModelId
        #expect(currentId == nil)
    }

    @Test func evictCurrentModel() async throws {
        let manager = ModelLifecycleManager(keepAliveDuration: 300)
        let stream = AsyncStream<String> { continuation in
            Task {
                await manager.setOnUnloadRequired { unloadedModelId in
                    continuation.yield(unloadedModelId)
                    continuation.finish()
                }
                await manager.finishLoading(modelId: "evicted-model")
                try? await manager.evictCurrentModel()
            }
        }

        var unloaded: String?
        for await id in stream {
            unloaded = id
        }

        #expect(unloaded == "evicted-model")
        let state = await manager.state
        #expect(state == .unloaded)
    }
}
