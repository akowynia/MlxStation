import Foundation
import Observation
import MLXCore

public enum LogLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    public var id: String { rawValue }

    public var sortOrder: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }
}

public struct LogEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let subsystem: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: LogLevel = .info,
        subsystem: String = "System",
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.subsystem = subsystem
        self.message = message
    }
}

@Observable
public final class LogManager: @unchecked Sendable {
    public var entries: [LogEntry] = []
    public let maxEntries: Int

    public var errorCount: Int {
        entries.filter { $0.level == .error }.count
    }

    public init(maxEntries: Int = 2000) {
        self.maxEntries = maxEntries
    }

    public func log(_ message: String, level: LogLevel = .info, subsystem: String = "System") {
        let entry = LogEntry(
            timestamp: Date(),
            level: level,
            subsystem: subsystem,
            message: SecretRedactor.redact(message)
        )
        if entries.count >= maxEntries {
            entries.removeFirst(entries.count - maxEntries + 1)
        }
        entries.append(entry)
    }

    public func debug(_ message: String, subsystem: String = "System") {
        log(message, level: .debug, subsystem: subsystem)
    }

    public func info(_ message: String, subsystem: String = "System") {
        log(message, level: .info, subsystem: subsystem)
    }

    public func warning(_ message: String, subsystem: String = "System") {
        log(message, level: .warning, subsystem: subsystem)
    }

    public func error(_ message: String, subsystem: String = "System") {
        log(message, level: .error, subsystem: subsystem)
    }

    public func clear() {
        entries.removeAll()
    }

    public func exportText() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return entries.map { entry in
            "[\(formatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(entry.subsystem)] \(entry.message)"
        }.joined(separator: "\n")
    }
}
