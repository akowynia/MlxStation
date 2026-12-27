import Foundation

public final class SwiftTokenStreamer: @unchecked Sendable {
    private let startTime: ContinuousClock.Instant
    private var firstTokenTime: ContinuousClock.Instant?
    private var tokenTimestamps: [ContinuousClock.Instant] = []
    private var currentIndex: Int = 0
    private let windowSize: Int
    private let lock = NSLock()

    public init(clock: ContinuousClock = ContinuousClock(), windowSize: Int = 5) {
        self.startTime = clock.now
        self.windowSize = max(windowSize, 2)
    }

    public func processChunk(_ text: String, isFinished: Bool = false) -> GenerationToken {
        lock.lock()
        defer { lock.unlock() }

        let now = ContinuousClock.now
        let isFirst = (currentIndex == 0)
        var ttftMs: Double?

        if isFirst {
            firstTokenTime = now
            let duration = startTime.duration(to: now)
            let seconds = Double(duration.components.seconds)
            let attoseconds = Double(duration.components.attoseconds)
            ttftMs = (seconds * 1000.0) + (attoseconds / 1_000_000_000_000_000.0)
        }

        tokenTimestamps.append(now)
        if tokenTimestamps.count > windowSize {
            tokenTimestamps.removeFirst(tokenTimestamps.count - windowSize)
        }

        var tps: Double?
        if tokenTimestamps.count >= 2,
           let firstInWindow = tokenTimestamps.first,
           let lastInWindow = tokenTimestamps.last {
            let duration = firstInWindow.duration(to: lastInWindow)
            let seconds = Double(duration.components.seconds) + (Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0)
            if seconds > 0.000001 {
                tps = Double(tokenTimestamps.count - 1) / seconds
            }
        }

        let token = GenerationToken(
            text: text,
            tokenIndex: currentIndex,
            isFirstToken: isFirst,
            ttftMs: ttftMs,
            tps: tps,
            isFinished: isFinished
        )
        currentIndex += 1
        return token
    }

    public var totalTokensProduced: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentIndex
    }
}

