import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case english = "en"
    case polish = "pl"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .english: return "English"
        case .polish: return "Polski"
        }
    }

    public var locale: Locale {
        switch self {
        case .system:
            return Locale.autoupdatingCurrent
        case .english:
            return Locale(identifier: "en")
        case .polish:
            return Locale(identifier: "pl")
        }
    }
}
