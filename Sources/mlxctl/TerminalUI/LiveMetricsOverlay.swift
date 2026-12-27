import Foundation

public final class LiveMetricsOverlay: @unchecked Sendable {
    private var isEnabled: Bool = true
    private var tokenCount: Int = 0
    private var startTime: Date?
    private var firstTokenTime: Date?

    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    public func toggle() -> Bool {
        isEnabled.toggle()
        return isEnabled
    }

    public func recordTokenStart() {
        startTime = Date()
        firstTokenTime = nil
        tokenCount = 0
    }

    public func recordTokenReceived() {
        if firstTokenTime == nil {
            firstTokenTime = Date()
        }
        tokenCount += 1
    }

    public func formatVRAM(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "-" }
        let gb = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        return String(format: "%.1f GB", gb)
    }

    public func renderInFlight(
        tps: Double,
        ttftMs: Double,
        vramBytes: Int64,
        engine: String
    ) -> String {
        let tpsStr = String(format: "%.1f t/s", tps)
        let ttftStr = ttftMs > 0 ? String(format: "%.0fms", ttftMs) : "-"
        let vramStr = formatVRAM(vramBytes)

        let content = "[TPS: \(tpsStr) | TTFT: \(ttftStr) | VRAM: \(vramStr) | Silnik: \(engine)]"
        return ANSIColor.colorize(content, color: .gray)
    }

    public func updateInFlight(
        tps: Double? = nil,
        ttftMs: Double? = nil,
        vramBytes: Int64 = 0,
        engine: String = "MLX-Swift"
    ) {
        guard isEnabled else { return }

        let calculatedTTFT: Double
        if let ttftMs = ttftMs {
            calculatedTTFT = ttftMs
        } else if let start = startTime, let first = firstTokenTime {
            calculatedTTFT = first.timeIntervalSince(start) * 1000.0
        } else {
            calculatedTTFT = 0.0
        }

        let calculatedTPS: Double
        if let tps = tps {
            calculatedTPS = tps
        } else if let first = firstTokenTime, tokenCount > 1 {
            let elapsed = Date().timeIntervalSince(first)
            calculatedTPS = elapsed > 0 ? Double(tokenCount) / elapsed : 0.0
        } else {
            calculatedTPS = 0.0
        }

        let line = renderInFlight(
            tps: calculatedTPS,
            ttftMs: calculatedTTFT,
            vramBytes: vramBytes,
            engine: engine
        )

        ANSIColor.clearLine()
        print(line, terminator: "")
        fflush(stdout)
    }

    public func finish(
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        totalDurationMs: Double? = nil,
        averageTPS: Double? = nil
    ) {
        ANSIColor.clearLine()

        let tokens = completionTokens ?? tokenCount
        let durationSec: Double
        if let totalDurationMs = totalDurationMs {
            durationSec = totalDurationMs / 1000.0
        } else if let start = startTime {
            durationSec = max(Date().timeIntervalSince(start), 0.001)
        } else {
            durationSec = 0.001
        }

        let avgTPS = averageTPS ?? (durationSec > 0 ? Double(tokens) / durationSec : 0.0)

        var summaryParts: [String] = []
        summaryParts.append("Tokeny: \(tokens)")
        if let prompt = promptTokens, prompt > 0 {
            summaryParts.append("prompt: \(prompt)")
        }
        summaryParts.append(String(format: "Czas: %.2fs", durationSec))
        summaryParts.append(String(format: "Śr. TPS: %.1f t/s", avgTPS))

        let summary = ANSIColor.dim("[\(summaryParts.joined(separator: " | "))]")
        print("\n" + summary)
        fflush(stdout)
    }
}
