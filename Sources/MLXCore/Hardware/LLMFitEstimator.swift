import Foundation

public enum LLMFitFitTier: String, Codable, Sendable, CaseIterable {
    case perfect = "perfect"
    case good = "good"
    case marginal = "marginal"
    case tooTight = "too_tight"
}

public struct LLMFitCatalogEntry: Codable, Sendable, Equatable {
    public let name: String
    public let parameterCountB: Double
    public let activeParameterCountB: Double
    public let isMoE: Bool
    public let defaultContextLength: Int
    public let qualityScore: Double
    public let useCase: String

    enum CodingKeys: String, CodingKey {
        case name
        case parameterCountB = "parameter_count_b"
        case activeParameterCountB = "active_parameter_count_b"
        case isMoE = "is_moe"
        case defaultContextLength = "default_context_length"
        case qualityScore = "quality_score"
        case useCase = "use_case"
    }

    public init(
        name: String,
        parameterCountB: Double,
        activeParameterCountB: Double? = nil,
        isMoE: Bool = false,
        defaultContextLength: Int = 32768,
        qualityScore: Double = 72.0,
        useCase: String = "general"
    ) {
        self.name = name
        self.parameterCountB = parameterCountB
        self.activeParameterCountB = activeParameterCountB ?? parameterCountB
        self.isMoE = isMoE
        self.defaultContextLength = defaultContextLength
        self.qualityScore = qualityScore
        self.useCase = useCase
    }
}

public struct LLMFitEstimate: Sendable, Codable, Equatable {
    public let fitTier: LLMFitFitTier
    public let estimatedMemoryBytes: Int64
    public let estimatedTps: Double
    public let fitScore: Double
    public let speedScore: Double
    public let qualityScore: Double
    public let contextScore: Double
    public let overallScore: Double
    public let recommendedQuantization: String
    public let parameterCountB: Double
    public let activeParameterCountB: Double
    public let isMoE: Bool
    public let isCatalogMatch: Bool
    public let isCalibrated: Bool
    public let attributionLabel: String

    public var estimatedMemoryGB: Double {
        Double(estimatedMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
    }

    public init(
        fitTier: LLMFitFitTier,
        estimatedMemoryBytes: Int64,
        estimatedTps: Double,
        fitScore: Double,
        speedScore: Double,
        qualityScore: Double,
        contextScore: Double,
        overallScore: Double,
        recommendedQuantization: String,
        parameterCountB: Double,
        activeParameterCountB: Double,
        isMoE: Bool,
        isCatalogMatch: Bool,
        isCalibrated: Bool,
        attributionLabel: String = "llmfit"
    ) {
        self.fitTier = fitTier
        self.estimatedMemoryBytes = estimatedMemoryBytes
        self.estimatedTps = estimatedTps
        self.fitScore = fitScore
        self.speedScore = speedScore
        self.qualityScore = qualityScore
        self.contextScore = contextScore
        self.overallScore = overallScore
        self.recommendedQuantization = recommendedQuantization
        self.parameterCountB = parameterCountB
        self.activeParameterCountB = activeParameterCountB
        self.isMoE = isMoE
        self.isCatalogMatch = isCatalogMatch
        self.isCalibrated = isCalibrated
        self.attributionLabel = attributionLabel
    }
}

public final class LLMFitEstimator: @unchecked Sendable {
    private let lock = NSLock()
    private var catalog: [LLMFitCatalogEntry]

    public static let sourceURLString = "https://raw.githubusercontent.com/AlexsJones/llmfit/main/llmfit-core/data/hf_models.json"
    public static let maxRemoteCatalogBytes = 10 * 1024 * 1024

    public init(catalog: [LLMFitCatalogEntry] = LLMFitEstimator.bundledCatalog) {
        self.catalog = catalog
    }

    public var catalogCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return catalog.count
    }

    public func updateCatalog(_ entries: [LLMFitCatalogEntry]) {
        guard !entries.isEmpty else { return }
        lock.lock()
        self.catalog = entries
        lock.unlock()
    }

    public func estimate(
        modelId: String,
        sizeBytes: Int64? = nil,
        quantization: String? = nil,
        contextLength: Int = 8192,
        kvBits: Int? = nil,
        hardware: HardwareProfile,
        calibrationMultiplier: Double = 1.0
    ) -> LLMFitEstimate {
        let lowerId = modelId.lowercased()
        let quant = inferQuantization(modelId: lowerId, explicitQuant: quantization)
        let bytesPerParam = bytesPerParameter(forQuant: quant)

        let matchedEntry = findBestCatalogMatch(for: lowerId)
        let parsedParams = Self.parseParameterCounts(from: lowerId)

        let totalParamsB: Double
        let activeParamsB: Double
        let isMoE: Bool
        let qualityBase: Double
        let maxModelContext: Int

        if let entry = matchedEntry {
            totalParamsB = entry.parameterCountB
            activeParamsB = entry.activeParameterCountB
            isMoE = entry.isMoE
            qualityBase = entry.qualityScore
            maxModelContext = entry.defaultContextLength
        } else if let parsed = parsedParams {
            totalParamsB = parsed.totalB
            activeParamsB = parsed.activeB
            isMoE = parsed.isMoE
            qualityBase = estimateQualityScore(paramsB: totalParamsB, quant: quant)
            maxModelContext = 32768
        } else if let diskBytes = sizeBytes, diskBytes > 0 {
            let approxParamsB = max(0.5, (Double(diskBytes) / 1_000_000_000.0) / max(0.35, bytesPerParam))
            totalParamsB = approxParamsB
            activeParamsB = approxParamsB
            isMoE = false
            qualityBase = estimateQualityScore(paramsB: approxParamsB, quant: quant)
            maxModelContext = 32768
        } else {
            totalParamsB = 7.0
            activeParamsB = 7.0
            isMoE = false
            qualityBase = 68.0
            maxModelContext = 32768
        }

        let weightBytes: Double
        if let diskBytes = sizeBytes, diskBytes > 100_000_000 {
            weightBytes = Double(diskBytes)
        } else {
            weightBytes = totalParamsB * 1_000_000_000.0 * bytesPerParam
        }

        let activeWeightGB: Double
        if isMoE && totalParamsB > 0 {
            let ratio = activeParamsB / totalParamsB
            activeWeightGB = (weightBytes / (1024.0 * 1024.0 * 1024.0)) * min(1.0, max(0.08, ratio + 0.05))
        } else {
            activeWeightGB = weightBytes / (1024.0 * 1024.0 * 1024.0)
        }

        let effectiveContext = max(512, min(contextLength, maxModelContext))
        let kvBitScale: Double = {
            switch kvBits {
            case 4: return 0.28
            case 8: return 0.52
            default: return 1.0
            }
        }()
        // Estimate KV cache size scaling with active parameter footprint and context length
        let kvGBPer1KTokens = max(0.025, 0.014 * sqrt(max(1.0, totalParamsB))) * kvBitScale
        let kvMemoryBytes = Double(effectiveContext / 1024) * kvGBPer1KTokens * 1024.0 * 1024.0 * 1024.0
        let runtimeOverheadBytes = 0.55 * 1024.0 * 1024.0 * 1024.0
        let totalEstimatedMemoryBytes = Int64((weightBytes + kvMemoryBytes + runtimeOverheadBytes).rounded())

        let usableVRAM = Double(max(1, hardware.usableVRAMBytes))
        let memUtilization = Double(totalEstimatedMemoryBytes) / usableVRAM

        let fitTier: LLMFitFitTier
        let fitScore: Double
        if memUtilization < 0.55 {
            fitTier = .perfect
            fitScore = min(100.0, 100.0 - (memUtilization * 20.0))
        } else if memUtilization < 0.78 {
            fitTier = .good
            fitScore = max(65.0, 90.0 - ((memUtilization - 0.55) / 0.23) * 25.0)
        } else if memUtilization < 0.96 {
            fitTier = .marginal
            fitScore = max(35.0, 65.0 - ((memUtilization - 0.78) / 0.18) * 30.0)
        } else {
            fitTier = .tooTight
            fitScore = max(5.0, 35.0 - min(30.0, (memUtilization - 0.96) * 50.0))
        }

        // Apple Silicon MLX memory-bandwidth roofline formula modeled after llmfit's fit.rs
        let baseEfficiency = hardware.isAppleSilicon ? 0.58 : 0.45
        let clampedCal = min(max(calibrationMultiplier, 0.5), 2.0)
        let effectiveBandwidth = hardware.estimatedMemoryBandwidthGBs * baseEfficiency * clampedCal
        let kvReadGB = (Double(effectiveContext / 1024) * kvGBPer1KTokens) * 0.25
        let memoryTrafficPerTokenGB = max(0.35, activeWeightGB + kvReadGB)

        var rawTps = effectiveBandwidth / memoryTrafficPerTokenGB
        if memUtilization >= 0.98 {
            // Severe swap / memory paging penalty when exceeding unified memory headroom
            rawTps *= 0.15
        } else if memUtilization >= 0.88 {
            rawTps *= 0.65
        }
        let estimatedTps = max(1.0, (rawTps * 10.0).rounded() / 10.0)

        let speedScore = min(100.0, max(5.0, (estimatedTps / 80.0) * 100.0))
        let quantPenalty: Double = quant.contains("4") ? 0.0 : (quant.contains("8") ? 3.0 : 5.0)
        let qualityScore = min(100.0, max(10.0, qualityBase + quantPenalty))
        let contextScore = min(100.0, max(20.0, (Double(effectiveContext) / Double(max(8192, maxModelContext))) * 100.0))

        let overall = (fitScore * 0.35) + (speedScore * 0.35) + (qualityScore * 0.20) + (contextScore * 0.10)
        let recommendedQuant = recommendQuantization(totalParamsB: totalParamsB, usableVRAMBytes: usableVRAM)

        return LLMFitEstimate(
            fitTier: fitTier,
            estimatedMemoryBytes: totalEstimatedMemoryBytes,
            estimatedTps: estimatedTps,
            fitScore: (fitScore * 10.0).rounded() / 10.0,
            speedScore: (speedScore * 10.0).rounded() / 10.0,
            qualityScore: (qualityScore * 10.0).rounded() / 10.0,
            contextScore: (contextScore * 10.0).rounded() / 10.0,
            overallScore: (overall * 10.0).rounded() / 10.0,
            recommendedQuantization: recommendedQuant,
            parameterCountB: totalParamsB,
            activeParameterCountB: activeParamsB,
            isMoE: isMoE,
            isCatalogMatch: matchedEntry != nil,
            isCalibrated: abs(clampedCal - 1.0) > 0.02,
            attributionLabel: "llmfit"
        )
    }

    /// Estimates model fit and speed across the combined Unified Memory of an `mlx.distributed` cluster.
    public func estimateForCluster(
        modelId: String,
        sizeBytes: Int64? = nil,
        quantization: String? = nil,
        contextLength: Int = 8192,
        kvBits: Int? = nil,
        localHardware: HardwareProfile,
        clusterConfig: ClusterConfig,
        calibrationMultiplier: Double = 1.0
    ) -> LLMFitEstimate {
        guard clusterConfig.isEnabled,
              clusterConfig.nodes.count >= 2,
              clusterConfig.totalClusterMemoryBytes > localHardware.totalMemoryBytes else {
            return estimate(
                modelId: modelId,
                sizeBytes: sizeBytes,
                quantization: quantization,
                contextLength: contextLength,
                kvBits: kvBits,
                hardware: localHardware,
                calibrationMultiplier: calibrationMultiplier
            )
        }

        let totalBytes = clusterConfig.totalClusterMemoryBytes
        let scaledBandwidth = localHardware.estimatedMemoryBandwidthGBs
            * clusterConfig.transport.bandwidthScalingFactor
            * min(Double(clusterConfig.nodes.count), 4.0)
            * 0.85

        let clusterHardware = HardwareProfile(
            chipName: "\(localHardware.chipName) Cluster (\(clusterConfig.nodes.count)x)",
            totalMemoryBytes: totalBytes,
            availableMemoryBytes: UInt64(Double(totalBytes) * 0.85),
            performanceCores: localHardware.performanceCores * clusterConfig.nodes.count,
            efficiencyCores: localHardware.efficiencyCores * clusterConfig.nodes.count,
            totalCores: localHardware.totalCores * clusterConfig.nodes.count,
            estimatedMemoryBandwidthGBs: max(localHardware.estimatedMemoryBandwidthGBs * 0.45, scaledBandwidth),
            isAppleSilicon: localHardware.isAppleSilicon
        )

        let base = estimate(
            modelId: modelId,
            sizeBytes: sizeBytes,
            quantization: quantization,
            contextLength: contextLength,
            kvBits: kvBits,
            hardware: clusterHardware,
            calibrationMultiplier: calibrationMultiplier
        )

        return LLMFitEstimate(
            fitTier: base.fitTier,
            estimatedMemoryBytes: base.estimatedMemoryBytes,
            estimatedTps: base.estimatedTps,
            fitScore: base.fitScore,
            speedScore: base.speedScore,
            qualityScore: base.qualityScore,
            contextScore: base.contextScore,
            overallScore: base.overallScore,
            recommendedQuantization: base.recommendedQuantization,
            parameterCountB: base.parameterCountB,
            activeParameterCountB: base.activeParameterCountB,
            isMoE: base.isMoE,
            isCatalogMatch: base.isCatalogMatch,
            isCalibrated: base.isCalibrated,
            attributionLabel: "llmfit-cluster (\(clusterConfig.nodes.count) nodes)"
        )
    }

    public func refreshFromRemote(cacheURL: URL? = nil) async throws -> Int {
        guard let url = URL(string: Self.sourceURLString),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "raw.githubusercontent.com" else {
            throw MLXStationError.invalidState("Invalid remote catalog URL")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        request.setValue("MLXStation/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw MLXStationError.invalidState("Remote llmfit catalog returned an error status")
        }
        guard data.count > 0 && data.count <= Self.maxRemoteCatalogBytes else {
            throw MLXStationError.invalidState("Remote llmfit catalog size out of safe bounds")
        }

        let parsed = try Self.parseRemoteCatalogJSON(data: data)
        guard !parsed.isEmpty else {
            throw MLXStationError.invalidState("Remote llmfit catalog contained no valid model entries")
        }

        updateCatalog(parsed)

        if let cacheURL {
            let parent = cacheURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            let encoded = try JSONEncoder().encode(parsed)
            try encoded.write(to: cacheURL, options: [.atomic])
        }

        return parsed.count
    }

    public func loadCachedCatalogIfPresent(at cacheURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheURL.path),
              let attrs = try? fm.attributesOfItem(atPath: cacheURL.path),
              let size = attrs[.size] as? Int64,
              size > 0,
              size <= Int64(Self.maxRemoteCatalogBytes),
              let data = try? Data(contentsOf: cacheURL),
              let entries = try? JSONDecoder().decode([LLMFitCatalogEntry].self, from: data),
              !entries.isEmpty else {
            return
        }
        updateCatalog(entries)
    }

    public static func parseRemoteCatalogJSON(data: Data) throws -> [LLMFitCatalogEntry] {
        guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw MLXStationError.invalidState("Invalid llmfit JSON format")
        }

        var entries: [LLMFitCatalogEntry] = []
        entries.reserveCapacity(min(rawArray.count, 1000))

        for item in rawArray.prefix(2000) {
            guard let name = (item["name"] as? String) ?? (item["model_name"] as? String),
                  !name.isEmpty else {
                continue
            }

            let paramsRaw: Double? = {
                if let p = item["parameter_count_b"] as? Double { return p }
                if let p = item["parameters_b"] as? Double { return p }
                if let p = item["parameters_raw"] as? Double { return p / 1_000_000_000.0 }
                if let pStr = item["parameter_count"] as? String {
                    return parseParameterCounts(from: pStr.lowercased())?.totalB
                }
                return parseParameterCounts(from: name.lowercased())?.totalB
            }()

            guard let totalB = paramsRaw, totalB > 0.1 else { continue }

            let activeB = (item["active_parameter_count_b"] as? Double)
                ?? (item["active_parameters_b"] as? Double)
                ?? totalB
            let isMoE = (item["is_moe"] as? Bool) ?? (activeB < totalB * 0.9)
            let contextLen = (item["context_length"] as? Int) ?? (item["default_context_length"] as? Int) ?? 32768
            let quality = (item["quality_score"] as? Double) ?? 72.0
            let useCase = (item["use_case"] as? String) ?? "general"

            entries.append(LLMFitCatalogEntry(
                name: name,
                parameterCountB: totalB,
                activeParameterCountB: activeB,
                isMoE: isMoE,
                defaultContextLength: contextLen,
                qualityScore: quality,
                useCase: useCase
            ))
        }
        return entries
    }

    private func findBestCatalogMatch(for lowerModelId: String) -> LLMFitCatalogEntry? {
        lock.lock()
        let entries = catalog
        lock.unlock()

        let normalizedId = lowerModelId
            .replacingOccurrences(of: "mlx-community/", with: "")
            .replacingOccurrences(of: "lmstudio-community/", with: "")

        var bestMatch: LLMFitCatalogEntry?
        var bestScore = 0

        for entry in entries {
            let entryNorm = entry.name.lowercased()
                .replacingOccurrences(of: "mlx-community/", with: "")
                .replacingOccurrences(of: "lmstudio-community/", with: "")

            if normalizedId == entryNorm {
                return entry
            }
            if normalizedId.contains(entryNorm) || entryNorm.contains(normalizedId) {
                let score = min(normalizedId.count, entryNorm.count)
                if score > bestScore {
                    bestScore = score
                    bestMatch = entry
                }
            }
        }
        return bestMatch
    }

    private func inferQuantization(modelId: String, explicitQuant: String?) -> String {
        if let q = explicitQuant?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !q.isEmpty {
            return q
        }
        if modelId.contains("nvfp4") || modelId.contains("mxfp4") || modelId.contains("fp4") { return "nvfp4" }
        if modelId.contains("2bit") || modelId.contains("q2") { return "2bit" }
        if modelId.contains("3bit") || modelId.contains("q3") { return "3bit" }
        if modelId.contains("4bit") || modelId.contains("4-bit") || modelId.contains("q4") { return "4bit" }
        if modelId.contains("5bit") || modelId.contains("q5") { return "5bit" }
        if modelId.contains("6bit") || modelId.contains("q6") { return "6bit" }
        if modelId.contains("8bit") || modelId.contains("8-bit") || modelId.contains("q8") { return "8bit" }
        if modelId.contains("fp16") || modelId.contains("bf16") || modelId.contains("16bit") { return "fp16" }
        return "4bit"
    }

    private func bytesPerParameter(forQuant quant: String) -> Double {
        let q = quant.lowercased()
        if q.contains("2") { return 0.32 }
        if q.contains("3") { return 0.44 }
        if q.contains("nvfp4") || q.contains("fp4") { return 0.56 }
        if q.contains("4") { return 0.56 }
        if q.contains("5") { return 0.70 }
        if q.contains("6") { return 0.82 }
        if q.contains("8") { return 1.08 }
        if q.contains("16") { return 2.0 }
        return 0.56
    }

    private func recommendQuantization(totalParamsB: Double, usableVRAMBytes: Double) -> String {
        let usableGB = usableVRAMBytes / (1024.0 * 1024.0 * 1024.0)
        if totalParamsB * 1.15 < usableGB * 0.65 {
            return "8bit"
        }
        if totalParamsB * 0.60 < usableGB * 0.85 {
            return "4bit"
        }
        return "3bit / 4bit"
    }

    private func estimateQualityScore(paramsB: Double, quant: String) -> Double {
        let base = min(94.0, 48.0 + (log2(max(1.0, paramsB)) * 8.2))
        let penalty = quant.contains("3") ? -5.0 : (quant.contains("2") ? -12.0 : 0.0)
        return max(30.0, base + penalty)
    }

    private static func parseParameterCounts(from lower: String) -> (totalB: Double, activeB: Double, isMoE: Bool)? {
        // Handle Gemma 4 effective parameter naming (e2b, e4b)
        if lower.contains("gemma-4-e2b") || lower.contains("gemma4-e2b") || lower.contains("e2b") {
            return (totalB: 5.1, activeB: 2.3, isMoE: false)
        }
        if lower.contains("gemma-4-e4b") || lower.contains("gemma4-e4b") || lower.contains("e4b") {
            return (totalB: 8.0, activeB: 4.5, isMoE: false)
        }

        // Check MoE notation like 30b-a3b or 235b-a22b or 8x7b
        let moePattern = #"(\d+(?:\.\d+)?)b[-_ ]a(\d+(?:\.\d+)?)b"#
        if let regex = try? NSRegularExpression(pattern: moePattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let r1 = Range(match.range(at: 1), in: lower),
           let r2 = Range(match.range(at: 2), in: lower),
           let total = Double(lower[r1]),
           let active = Double(lower[r2]) {
            return (totalB: total, activeB: active, isMoE: true)
        }

        let stdPattern = #"(?:^|[-_ /])(\d+(?:\.\d+)?)b(?:[-_ .]|$)"#
        if let regex = try? NSRegularExpression(pattern: stdPattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let r1 = Range(match.range(at: 1), in: lower),
           let total = Double(lower[r1]) {
            return (totalB: total, activeB: total, isMoE: false)
        }

        return nil
    }

    public static let bundledCatalog: [LLMFitCatalogEntry] = [
        LLMFitCatalogEntry(name: "gemma-4-e2b-it", parameterCountB: 5.1, activeParameterCountB: 2.3, isMoE: false, defaultContextLength: 131072, qualityScore: 73.0, useCase: "general"),
        LLMFitCatalogEntry(name: "gemma-4-e4b-it", parameterCountB: 8.0, activeParameterCountB: 4.5, isMoE: false, defaultContextLength: 131072, qualityScore: 79.0, useCase: "general"),
        LLMFitCatalogEntry(name: "gemma-4-12b-it", parameterCountB: 12.0, activeParameterCountB: 12.0, isMoE: false, defaultContextLength: 131072, qualityScore: 84.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "gemma-4-26b-a4b-it", parameterCountB: 26.0, activeParameterCountB: 4.0, isMoE: true, defaultContextLength: 262144, qualityScore: 87.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "gemma-4-31b-it", parameterCountB: 31.0, activeParameterCountB: 31.0, isMoE: false, defaultContextLength: 262144, qualityScore: 89.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "gemma-2-2b-it", parameterCountB: 2.6, defaultContextLength: 8192, qualityScore: 63.0, useCase: "general"),
        LLMFitCatalogEntry(name: "gemma-2-9b-it", parameterCountB: 9.2, defaultContextLength: 8192, qualityScore: 76.0, useCase: "general"),
        LLMFitCatalogEntry(name: "gemma-2-27b-it", parameterCountB: 27.2, defaultContextLength: 8192, qualityScore: 83.0, useCase: "general"),
        LLMFitCatalogEntry(name: "qwen3.5-4b", parameterCountB: 4.2, defaultContextLength: 262144, qualityScore: 76.0, useCase: "general"),
        LLMFitCatalogEntry(name: "qwen3.5-9b", parameterCountB: 9.0, defaultContextLength: 262144, qualityScore: 83.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "qwen3.5-27b", parameterCountB: 27.0, defaultContextLength: 262144, qualityScore: 88.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen3.5-35b-a3b", parameterCountB: 35.0, activeParameterCountB: 3.0, isMoE: true, defaultContextLength: 262144, qualityScore: 87.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen3-8b", parameterCountB: 8.2, defaultContextLength: 131072, qualityScore: 80.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "qwen3-14b", parameterCountB: 14.8, defaultContextLength: 131072, qualityScore: 84.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "qwen3-30b-a3b", parameterCountB: 30.5, activeParameterCountB: 3.3, isMoE: true, defaultContextLength: 131072, qualityScore: 85.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen2.5-coder-7b-instruct", parameterCountB: 7.6, defaultContextLength: 131072, qualityScore: 77.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen2.5-coder-14b-instruct", parameterCountB: 14.8, defaultContextLength: 131072, qualityScore: 82.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen2.5-coder-32b-instruct", parameterCountB: 32.5, defaultContextLength: 131072, qualityScore: 87.0, useCase: "coding"),
        LLMFitCatalogEntry(name: "qwen2.5-7b-instruct", parameterCountB: 7.6, defaultContextLength: 131072, qualityScore: 75.0, useCase: "general"),
        LLMFitCatalogEntry(name: "qwen2.5-14b-instruct", parameterCountB: 14.8, defaultContextLength: 131072, qualityScore: 81.0, useCase: "general"),
        LLMFitCatalogEntry(name: "qwen2.5-32b-instruct", parameterCountB: 32.5, defaultContextLength: 131072, qualityScore: 86.0, useCase: "general"),
        LLMFitCatalogEntry(name: "ministral-3-8b-instruct", parameterCountB: 8.4, defaultContextLength: 131072, qualityScore: 78.0, useCase: "general"),
        LLMFitCatalogEntry(name: "mistral-7b-instruct-v0.3", parameterCountB: 7.2, defaultContextLength: 32768, qualityScore: 72.0, useCase: "general"),
        LLMFitCatalogEntry(name: "llama-3.2-1b-instruct", parameterCountB: 1.2, defaultContextLength: 131072, qualityScore: 56.0, useCase: "general"),
        LLMFitCatalogEntry(name: "llama-3.2-3b-instruct", parameterCountB: 3.2, defaultContextLength: 131072, qualityScore: 67.0, useCase: "general"),
        LLMFitCatalogEntry(name: "meta-llama-3.1-8b-instruct", parameterCountB: 8.0, defaultContextLength: 131072, qualityScore: 75.0, useCase: "general"),
        LLMFitCatalogEntry(name: "llama-3.3-70b-instruct", parameterCountB: 70.6, defaultContextLength: 131072, qualityScore: 89.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "deepseek-r1-distill-qwen-7b", parameterCountB: 7.6, defaultContextLength: 131072, qualityScore: 77.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "deepseek-r1-distill-qwen-14b", parameterCountB: 14.8, defaultContextLength: 131072, qualityScore: 83.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "deepseek-r1-distill-qwen-32b", parameterCountB: 32.5, defaultContextLength: 131072, qualityScore: 87.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "phi-4", parameterCountB: 14.7, defaultContextLength: 16384, qualityScore: 83.0, useCase: "reasoning"),
        LLMFitCatalogEntry(name: "gpt-oss-20b", parameterCountB: 21.0, activeParameterCountB: 3.6, isMoE: true, defaultContextLength: 131072, qualityScore: 84.0, useCase: "reasoning")
    ]
}
