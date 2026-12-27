import Foundation

public enum APIKeyRole: String, Sendable, Codable, Equatable {
    case none
    case inference
    case admin

    public var canAccessInference: Bool {
        switch self {
        case .inference, .admin:
            return true
        case .none:
            return false
        }
    }

    public var canAccessAdmin: Bool {
        self == .admin
    }
}

public struct SecurityConfiguration: Sendable {
    public var requireAuthOnLocalhost: Bool
    public var exposeToNetwork: Bool
    public var allowedOrigins: [String]
    public var allowedHosts: [String]
    public var tokenValidator: (@Sendable (String) async -> APIKeyRole)?

    public init(
        requireAuthOnLocalhost: Bool = false,
        exposeToNetwork: Bool = false,
        allowedOrigins: [String] = [],
        allowedHosts: [String] = [],
        tokenValidator: (@Sendable (String) async -> APIKeyRole)? = nil
    ) {
        self.requireAuthOnLocalhost = requireAuthOnLocalhost
        self.exposeToNetwork = exposeToNetwork
        self.allowedOrigins = allowedOrigins
        self.allowedHosts = allowedHosts
        self.tokenValidator = tokenValidator
    }

    public var isAuthRequired: Bool {
        exposeToNetwork || requireAuthOnLocalhost
    }
}
