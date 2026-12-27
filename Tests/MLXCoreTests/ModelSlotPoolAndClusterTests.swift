import Testing
import Foundation
import MLXCore

@Suite("ModelSlotPool & Distributed Cluster Tests")
struct ModelSlotPoolAndClusterTests {

    actor EvictionRecorder {
        var evicted: [String] = []
        func record(_ modelId: String) { evicted.append(modelId) }
        func snapshot() -> [String] { evicted }
    }

    @Test func testLRUEvictionRespectsPinnedModelsAndMemoryBudget() async throws {
        let gb: Int64 = 1024 * 1024 * 1024
        let pool = ModelSlotPool(maxConcurrentModels: 4, memoryBudgetBytes: 20 * gb)
        let recorder = EvictionRecorder()
        await pool.setOnSlotEvicted { id in
            await recorder.record(id)
        }

        // Load Model A (8 GB, unpinned) and Model B (8 GB, pinned)
        let ev1 = try await pool.registerLoad(
            modelId: "model-a",
            engineType: "native_swift",
            estimatedMemoryBytes: 8 * gb,
            isPinned: false
        )
        #expect(ev1.isEmpty)

        let ev2 = try await pool.registerLoad(
            modelId: "model-b",
            engineType: "native_swift",
            estimatedMemoryBytes: 8 * gb,
            isPinned: true
        )
        #expect(ev2.isEmpty)

        // Ensure Model A is strictly older than Model B
        try await Task.sleep(nanoseconds: 10_000_000)
        await pool.touch(modelId: "model-b")

        // Loading Model C (10 GB) exceeds 20 GB budget -> MUST evict oldest unpinned (model-a), keeping pinned model-b
        let ev3 = try await pool.registerLoad(
            modelId: "model-c",
            engineType: "python_mlx",
            estimatedMemoryBytes: 10 * gb,
            isPinned: true
        )
        #expect(ev3 == ["model-a"])
        #expect(await recorder.snapshot() == ["model-a"])
        #expect(await pool.slot(for: "model-a") == nil)
        #expect(await pool.slot(for: "model-b") != nil)
        #expect(await pool.slot(for: "model-c") != nil)
        #expect(await pool.totalAllocatedBytes() <= 20 * gb)

        // All remaining slots are pinned -> loading another 8 GB model must throw budget error
        await #expect(throws: MLXStationError.self) {
            _ = try await pool.registerLoad(
                modelId: "model-d",
                engineType: "native_swift",
                estimatedMemoryBytes: 8 * gb,
                isPinned: false
            )
        }

        // Unpin model-c and trigger memory pressure oldest-inactive eviction
        await pool.setPinned(modelId: "model-c", isPinned: false)
        let pressureEvicted = await pool.evictOldestInactiveSlot()
        #expect(pressureEvicted == "model-c")
    }

    @Test func testClusterLLMFitEstimatorEnables70BModelsAndBlocksInjection() throws {
        let estimator = LLMFitEstimator()
        let mac32 = HardwareProfile(
            chipName: "Apple M3 Max",
            totalMemoryBytes: 32 * 1024 * 1024 * 1024,
            availableMemoryBytes: 24 * 1024 * 1024 * 1024,
            performanceCores: 10,
            efficiencyCores: 4,
            totalCores: 14,
            estimatedMemoryBandwidthGBs: 300,
            isAppleSilicon: true
        )

        let singleEst = estimator.estimate(
            modelId: "mlx-community/Llama-3.3-70B-Instruct-4bit",
            hardware: mac32
        )
        #expect(singleEst.fitTier == .tooTight)

        let cluster = ClusterConfig(
            isEnabled: true,
            backend: .ring,
            transport: .thunderbolt,
            nodes: [
                ClusterNodeConfig(hostname: "mac-studio-1.local", ipAddress: "10.0.0.1", memoryGB: 32, isLocal: true),
                ClusterNodeConfig(hostname: "mac-studio-2.local", ipAddress: "10.0.0.2", memoryGB: 32, isLocal: false, sshUser: "mlx")
            ]
        )

        let clusterEst = estimator.estimateForCluster(
            modelId: "mlx-community/Llama-3.3-70B-Instruct-4bit",
            localHardware: mac32,
            clusterConfig: cluster
        )
        #expect(clusterEst.fitTier != .tooTight)
        #expect(clusterEst.attributionLabel.contains("llmfit-cluster"))

        let hostfileData = try cluster.generateHostfileJSON()
        let hostfileJSON = String(data: hostfileData, encoding: .utf8) ?? ""
        #expect(hostfileJSON.contains("10.0.0.1"))
        #expect(hostfileJSON.contains("mlx@10.0.0.2"))

        let launchArgs = try cluster.buildMLXLaunchArguments(
            hostfilePath: "/tmp/hostfile.json",
            runnerScriptPath: "/tmp/runner.py",
            socketPath: "/tmp/mlx.sock"
        )
        #expect(launchArgs.contains("mlx.launch"))
        #expect(launchArgs.contains("ring"))

        // Reject shell injection characters in hostname
        let evilCluster = ClusterConfig(
            isEnabled: true,
            nodes: [
                ClusterNodeConfig(hostname: "mac; rm -rf /", ipAddress: "10.0.0.1", memoryGB: 32)
            ]
        )
        #expect(throws: MLXStationError.self) {
            try evilCluster.validate()
        }
    }
}
