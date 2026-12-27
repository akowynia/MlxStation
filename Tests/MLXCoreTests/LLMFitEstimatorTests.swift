import Foundation
import Testing
@testable import MLXCore

@Suite("LLMFit Estimator Tests")
struct LLMFitEstimatorTests {
    @Test func detectsAppleSiliconBandwidthByChip() {
        let gb24: UInt64 = 24 * 1024 * 1024 * 1024
        let gb128: UInt64 = 128 * 1024 * 1024 * 1024

        #expect(HardwareProfileDetector.estimateMemoryBandwidthGBs(chipName: "Apple M4", totalMemoryBytes: gb24) == 120.0)
        #expect(HardwareProfileDetector.estimateMemoryBandwidthGBs(chipName: "Apple M4 Pro", totalMemoryBytes: gb24) == 273.0)
        #expect(HardwareProfileDetector.estimateMemoryBandwidthGBs(chipName: "Apple M4 Max", totalMemoryBytes: gb128) == 546.0)
        #expect(HardwareProfileDetector.estimateMemoryBandwidthGBs(chipName: "Apple M1", totalMemoryBytes: gb24) == 68.25)
    }

    @Test func fitTiersAndKVQuantizationScaling() {
        let estimator = LLMFitEstimator()
        let hw24 = HardwareProfile(
            chipName: "Apple M4",
            totalMemoryBytes: 24 * 1024 * 1024 * 1024,
            availableMemoryBytes: 16 * 1024 * 1024 * 1024,
            performanceCores: 4,
            efficiencyCores: 6,
            totalCores: 10,
            estimatedMemoryBandwidthGBs: 120.0,
            isAppleSilicon: true
        )

        let smallFit = estimator.estimate(
            modelId: "mlx-community/gemma-4-e2b-it-4bit",
            sizeBytes: 3_583_088_661,
            quantization: "4bit",
            contextLength: 8192,
            hardware: hw24
        )
        #expect(smallFit.fitTier == .perfect)
        #expect(smallFit.estimatedTps > 15.0)
        #expect(smallFit.attributionLabel == "llmfit")

        let hugeFit = estimator.estimate(
            modelId: "mlx-community/Llama-3.3-70B-Instruct-4bit",
            sizeBytes: 40_000_000_000,
            quantization: "4bit",
            contextLength: 32768,
            hardware: hw24
        )
        #expect(hugeFit.fitTier == .tooTight)

        let fp16KV = estimator.estimate(
            modelId: "mlx-community/Qwen3.5-9B-MLX-4bit",
            sizeBytes: 5_977_074_591,
            quantization: "4bit",
            contextLength: 65536,
            kvBits: nil,
            hardware: hw24
        )
        let int4KV = estimator.estimate(
            modelId: "mlx-community/Qwen3.5-9B-MLX-4bit",
            sizeBytes: 5_977_074_591,
            quantization: "4bit",
            contextLength: 65536,
            kvBits: 4,
            hardware: hw24
        )
        #expect(int4KV.estimatedMemoryBytes < fp16KV.estimatedMemoryBytes)
    }

    @Test func moeModelUsesActiveParametersForSpeed() {
        let estimator = LLMFitEstimator()
        let hw64 = HardwareProfile(
            chipName: "Apple M4 Max",
            totalMemoryBytes: 64 * 1024 * 1024 * 1024,
            availableMemoryBytes: 48 * 1024 * 1024 * 1024,
            performanceCores: 12,
            efficiencyCores: 4,
            totalCores: 16,
            estimatedMemoryBandwidthGBs: 546.0,
            isAppleSilicon: true
        )

        let moe = estimator.estimate(modelId: "mlx-community/Qwen3-30B-A3B-4bit", hardware: hw64)
        let dense = estimator.estimate(modelId: "mlx-community/Qwen2.5-32B-Instruct-4bit", hardware: hw64)
        #expect(moe.isMoE == true)
        #expect(moe.activeParameterCountB < 5.0)
        #expect(moe.estimatedTps > dense.estimatedTps * 2.0)
    }
}
