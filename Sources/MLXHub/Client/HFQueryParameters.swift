import Foundation

public struct HFQueryParameters: Sendable, Equatable {
    public static let minLimit = 1
    public static let maxLimit = 1000
    private static let maxParamLength = 200

    public var filter: String?
    public var additionalFilters: [String]
    public var pipelineTag: String?
    public var search: String?
    public var author: String?
    public var sort: String
    public var direction: Int
    public var limit: Int

    public init(
        filter: String? = "mlx",
        additionalFilters: [String] = [],
        pipelineTag: String? = nil,
        search: String? = nil,
        author: String? = nil,
        sort: String = "downloads",
        direction: Int = -1,
        limit: Int = 100
    ) {
        self.filter = filter
        self.additionalFilters = additionalFilters
        self.pipelineTag = pipelineTag
        self.search = search
        self.author = author
        self.sort = sort
        self.direction = direction >= 0 ? 1 : -1
        self.limit = min(max(limit, Self.minLimit), Self.maxLimit)
    }

    public func buildURLComponents(baseURL: URL = URL(string: "https://huggingface.co/api/models")!) -> URLComponents {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []

        if let filter = Self.sanitize(filter) {
            items.append(URLQueryItem(name: "filter", value: filter))
        }
        for extra in additionalFilters {
            if let sanitized = Self.sanitize(extra) {
                items.append(URLQueryItem(name: "filter", value: sanitized))
            }
        }
        if let pipelineTag = Self.sanitize(pipelineTag) {
            items.append(URLQueryItem(name: "pipeline_tag", value: pipelineTag))
        }
        if let search = Self.sanitize(search) {
            items.append(URLQueryItem(name: "search", value: search))
        }
        if let author = Self.sanitize(author) {
            items.append(URLQueryItem(name: "author", value: author))
        }

        let safeSort = Self.sanitize(sort) ?? "downloads"
        let clampedLimit = min(max(limit, Self.minLimit), Self.maxLimit)
        let normalizedDirection = direction >= 0 ? 1 : -1

        items.append(URLQueryItem(name: "sort", value: safeSort))
        items.append(URLQueryItem(name: "direction", value: "\(normalizedDirection)"))
        items.append(URLQueryItem(name: "limit", value: "\(clampedLimit)"))
        items.append(URLQueryItem(name: "full", value: "true"))

        components.queryItems = items
        return components
    }

    private static func sanitize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleanedScalars = raw.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        let cleaned = String(String.UnicodeScalarView(cleanedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxParamLength {
            return String(cleaned.prefix(maxParamLength))
        }
        return cleaned
    }
}
