import Foundation

public final class ProgressBar: @unchecked Sendable {
    private let barWidth: Int
    private var lastBytes: Int64 = 0
    private var lastTime: Date = Date()
    private var smoothedSpeed: Double = 0.0

    public init(barWidth: Int = 28) {
        self.barWidth = barWidth
    }

    public func formatETA(remainingBytes: Int64, speedBytesPerSec: Double) -> String {
        guard speedBytesPerSec > 1024, remainingBytes > 0 else { return "ETA: --" }
        let seconds = Double(remainingBytes) / speedBytesPerSec
        if seconds > 86400 {
            return "ETA: >1d"
        } else if seconds >= 3600 {
            let hours = Int(seconds) / 3600
            let minutes = (Int(seconds) % 3600) / 60
            return "ETA: \(hours)h \(minutes)m"
        } else if seconds >= 60 {
            let minutes = Int(seconds) / 60
            let secs = Int(seconds) % 60
            return "ETA: \(minutes)m \(secs)s"
        } else {
            return "ETA: \(Int(seconds))s"
        }
    }

    public func formatSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec <= 0 { return "0 MB/s" }
        let mbPerSec = bytesPerSec / (1024.0 * 1024.0)
        if mbPerSec >= 1000 {
            return String(format: "%.1f GB/s", mbPerSec / 1024.0)
        }
        return String(format: "%.1f MB/s", mbPerSec)
    }

    public func render(
        completedBytes: Int64,
        totalBytes: Int64,
        speedBytesPerSec: Double,
        prefix: String = "Pobieranie:"
    ) -> String {
        guard totalBytes > 0 else {
            let completedStr = TableRenderer.formatBytes(completedBytes)
            return "\(prefix) \(completedStr)"
        }

        let fraction = min(max(Double(completedBytes) / Double(totalBytes), 0.0), 1.0)
        let percent = Int(fraction * 100)

        let filledWidth = Int(round(Double(barWidth) * fraction))
        let emptyWidth = max(barWidth - filledWidth, 0)

        let barContent: String
        if fraction >= 1.0 {
            barContent = String(repeating: "=", count: barWidth)
        } else if filledWidth > 0 {
            barContent = String(repeating: "=", count: filledWidth - 1) + ">" + String(repeating: "-", count: emptyWidth)
        } else {
            barContent = ">" + String(repeating: "-", count: max(barWidth - 1, 0))
        }

        let completedStr = TableRenderer.formatBytes(completedBytes)
        let totalStr = TableRenderer.formatBytes(totalBytes)
        let speedStr = formatSpeed(speedBytesPerSec)
        let etaStr = formatETA(remainingBytes: max(totalBytes - completedBytes, 0), speedBytesPerSec: speedBytesPerSec)

        let coloredBar = ANSIColor.colorize("[\(barContent)]", color: .cyan)
        let coloredPercent = ANSIColor.colorize("\(percent)%", color: .green, bold: true)

        return "\(prefix) \(coloredBar) \(coloredPercent) (\(completedStr) / \(totalStr)) \(speedStr) \(etaStr)"
    }

    public func update(completedBytes: Int64, totalBytes: Int64, prefix: String = "Pobieranie:") {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTime)
        if elapsed >= 0.25 {
            let bytesDelta = completedBytes - lastBytes
            let instantSpeed = Double(bytesDelta) / elapsed
            if smoothedSpeed == 0.0 {
                smoothedSpeed = instantSpeed
            } else {
                smoothedSpeed = 0.7 * smoothedSpeed + 0.3 * instantSpeed
            }
            lastBytes = completedBytes
            lastTime = now
        }

        let line = render(
            completedBytes: completedBytes,
            totalBytes: totalBytes,
            speedBytesPerSec: smoothedSpeed,
            prefix: prefix
        )

        ANSIColor.clearLine()
        print(line, terminator: "")
        fflush(stdout)
    }

    public func finish(message: String) {
        ANSIColor.clearLine()
        print(message)
        fflush(stdout)
    }
}
