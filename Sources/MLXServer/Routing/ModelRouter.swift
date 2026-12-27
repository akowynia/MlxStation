import Foundation
import Darwin
import MLXCore

/// Optional sampling and context overrides associated with a virtual routing alias.
public struct RoutingProfileOverride: Codable, Sendable, Equatable {
    public let temperature: Float?
    public let topP: Float?
    public let maxTokens: Int?
    public let contextLength: Int?
    public let systemPrompt: String?

    public init(
        temperature: Float? = nil,
        topP: Float? = nil,
        maxTokens: Int? = nil,
        contextLength: Int? = nil,
        systemPrompt: String? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.contextLength = contextLength
        self.systemPrompt = systemPrompt
    }
}

/// Configuration for a virtual model alias mapping to a primary model and optional fallback.
public struct ModelAliasRoute: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let alias: String
    public let primaryModelId: String
    public let fallbackModelId: String?
    public let profileOverride: RoutingProfileOverride?
    public let fallbackOnMemoryWarning: Bool

    public init(
        alias: String,
        primaryModelId: String,
        fallbackModelId: String? = nil,
        profileOverride: RoutingProfileOverride? = nil,
        fallbackOnMemoryWarning: Bool = true
    ) {
        let normalized = Self.normalizeAlias(alias)
        self.id = normalized
        self.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        self.primaryModelId = primaryModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFallback = fallbackModelId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fallbackModelId = (trimmedFallback?.isEmpty == false) ? trimmedFallback : nil
        self.profileOverride = profileOverride
        self.fallbackOnMemoryWarning = fallbackOnMemoryWarning
    }

    public static func normalizeAlias(_ raw: String) -> String {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasSuffix(":latest") {
            normalized = String(normalized.dropLast(":latest".count))
        }
        return normalized
    }
}

/// Outcome of routing an inbound model identifier through configured aliases.
public struct ModelRoutingResolution: Sendable, Equatable {
    public let requestedName: String
    public let matchedAlias: String?
    public let targetModelId: String
    public let usedFallback: Bool
    public let fallbackReason: String?
    public let profileOverride: RoutingProfileOverride?

    public init(
        requestedName: String,
        matchedAlias: String? = nil,
        targetModelId: String,
        usedFallback: Bool = false,
        fallbackReason: String? = nil,
        profileOverride: RoutingProfileOverride? = nil
    ) {
        self.requestedName = requestedName
        self.matchedAlias = matchedAlias
        self.targetModelId = targetModelId
        self.usedFallback = usedFallback
        self.fallbackReason = fallbackReason
        self.profileOverride = profileOverride
    }
}

public enum ModelRouterError: Error, LocalizedError, Sendable, Equatable {
    case invalidAlias(String)
    case invalidModelId(String)
    case selfReference(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAlias(let msg): return "Invalid routing alias: \(msg)"
        case .invalidModelId(let msg): return "Invalid target model ID: \(msg)"
        case .selfReference(let alias): return "Routing alias '\(alias)' cannot reference itself as primary or fallback model."
        }
    }
}

/// Smart virtual alias router integrated with MemoryPressureMonitor for automatic
/// fallback to lighter models during memory warning or critical pressure events.
public actor ModelRouter {
    private var routes: [String: ModelAliasRoute] = [:]
    private let persistenceURL: URL?
    private let memoryPressureMonitor: MemoryPressureMonitor?

    public init(
        initialRoutes: [ModelAliasRoute] = [],
        persistenceURL: URL? = nil,
        memoryPressureMonitor: MemoryPressureMonitor? = nil
    ) {
        self.persistenceURL = persistenceURL
        self.memoryPressureMonitor = memoryPressureMonitor
        for route in initialRoutes {
            let key = ModelAliasRoute.normalizeAlias(route.alias)
            if !key.isEmpty {
                self.routes[key] = route
            }
        }
    }

    public func loadFromDisk() {
        guard let persistenceURL, FileManager.default.fileExists(atPath: persistenceURL.path) else {
            return
        }
        guard let data = try? Data(contentsOf: persistenceURL),
              let decoded = try? JSONDecoder().decode([ModelAliasRoute].self, from: data) else {
            return
        }
        var loaded: [String: ModelAliasRoute] = [:]
        for route in decoded {
            let key = ModelAliasRoute.normalizeAlias(route.alias)
            if !key.isEmpty && !route.primaryModelId.isEmpty {
                loaded[key] = route
            }
        }
        self.routes = loaded
    }

    public func allRoutes() -> [ModelAliasRoute] {
        routes.values.sorted { $0.id < $1.id }
    }

    public func route(forAlias alias: String) -> ModelAliasRoute? {
        routes[ModelAliasRoute.normalizeAlias(alias)]
    }

    public func upsertRoute(_ route: ModelAliasRoute) throws {
        try validate(route)
        let key = ModelAliasRoute.normalizeAlias(route.alias)
        let normalizedRoute = ModelAliasRoute(
            alias: key,
            primaryModelId: route.primaryModelId,
            fallbackModelId: route.fallbackModelId,
            profileOverride: route.profileOverride,
            fallbackOnMemoryWarning: route.fallbackOnMemoryWarning
        )
        routes[key] = normalizedRoute
        try persistIfConfigured()
    }

    @discardableResult
    public func deleteRoute(alias: String) throws -> Bool {
        let key = ModelAliasRoute.normalizeAlias(alias)
        guard routes.removeValue(forKey: key) != nil else {
            return false
        }
        try persistIfConfigured()
        return true
    }

    /// Resolves a requested model name against configured virtual aliases and current memory pressure.
    public func resolve(modelName: String) async -> ModelRoutingResolution {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ModelAliasRoute.normalizeAlias(trimmed)

        guard !key.isEmpty, let route = routes[key] else {
            return ModelRoutingResolution(
                requestedName: trimmed,
                targetModelId: trimmed
            )
        }

        let pressureLevel = await memoryPressureMonitor?.currentLevel ?? .normal
        let shouldFallback = (pressureLevel == .warning || pressureLevel == .critical)
            && route.fallbackOnMemoryWarning

        if shouldFallback, let fallback = route.fallbackModelId, !fallback.isEmpty {
            let reason = pressureLevel == .critical
                ? "memory_pressure_critical"
                : "memory_pressure_warning"
            return ModelRoutingResolution(
                requestedName: trimmed,
                matchedAlias: route.alias,
                targetModelId: fallback,
                usedFallback: true,
                fallbackReason: reason,
                profileOverride: route.profileOverride
            )
        }

        return ModelRoutingResolution(
            requestedName: trimmed,
            matchedAlias: route.alias,
            targetModelId: route.primaryModelId,
            usedFallback: false,
            fallbackReason: nil,
            profileOverride: route.profileOverride
        )
    }

    private func validate(_ route: ModelAliasRoute) throws {
        let rawAlias = route.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ModelAliasRoute.normalizeAlias(rawAlias)

        guard !key.isEmpty else {
            throw ModelRouterError.invalidAlias("Alias cannot be empty.")
        }
        guard key.count <= 64 else {
            throw ModelRouterError.invalidAlias("Alias must be 64 characters or fewer.")
        }
        if key.contains("\0") || key.contains("..") || key.contains("/") || key.contains("\\") {
            throw ModelRouterError.invalidAlias("Alias contains forbidden characters.")
        }
        if key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw ModelRouterError.invalidAlias("Alias contains control characters.")
        }

        let primary = route.primaryModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primary.isEmpty, !primary.contains("\0"), !primary.contains("..") else {
            throw ModelRouterError.invalidModelId("Primary model ID is invalid.")
        }
        if ModelAliasRoute.normalizeAlias(primary) == key {
            throw ModelRouterError.selfReference(key)
        }

        if let fallback = route.fallbackModelId?.trimmingCharacters(in: .whitespacesAndNewlines), !fallback.isEmpty {
            if fallback.contains("\0") || fallback.contains("..") {
                throw ModelRouterError.invalidModelId("Fallback model ID is invalid.")
            }
            if ModelAliasRoute.normalizeAlias(fallback) == key {
                throw ModelRouterError.selfReference(key)
            }
        }
    }

    private func persistIfConfigured() throws {
        guard let persistenceURL else { return }
        let directory = persistenceURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let sorted = routes.values.sorted { $0.id < $1.id }
        let data = try encoder.encode(sorted)
        try data.write(to: persistenceURL, options: .atomic)
        chmod(persistenceURL.path, 0o600)
    }
}
