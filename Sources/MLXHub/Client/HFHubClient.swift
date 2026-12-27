import Foundation
import MLXCore

public struct HFSearchPage: Sendable, Equatable {
    public let models: [HFModelCard]
    public let nextPageURL: URL?

    public init(models: [HFModelCard], nextPageURL: URL? = nil) {
        self.models = models
        self.nextPageURL = nextPageURL
    }
}

public final class RedirectStrippingAuthDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let allowedHost: String?

    public init(allowedHost: String?) {
        self.allowedHost = allowedHost?.lowercased()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var nextRequest = request
        let targetHost = request.url?.host?.lowercased()
        if let allowed = allowedHost, targetHost != allowed {
            nextRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(nextRequest)
    }
}

public actor HFHubClient {
    private let session: URLSession
    private let baseURL: URL
    private let decoder: JSONDecoder
    private let tokenProvider: (@Sendable () async -> String?)?
    private let redirectDelegate: RedirectStrippingAuthDelegate

    public init(
        session: URLSession = .shared,
        baseURL: URL = URL(string: "https://huggingface.co")!,
        tokenProvider: (@Sendable () async -> String?)? = nil
    ) {
        self.session = session
        self.baseURL = baseURL
        self.decoder = JSONDecoder()
        self.tokenProvider = tokenProvider
        self.redirectDelegate = RedirectStrippingAuthDelegate(allowedHost: baseURL.host)
    }

    public var allowedAuthHost: String? {
        baseURL.host?.lowercased()
    }

    public func authorizedRequest(for url: URL, accept: String? = nil) async -> URLRequest {
        var request = URLRequest(url: url)
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if let allowed = baseURL.host?.lowercased(),
           url.host?.lowercased() == allowed,
           let token = await tokenProvider?(),
           !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public func makeDownloadRequest(for url: URL) async -> URLRequest {
        var request = await authorizedRequest(for: url)
        request.timeoutInterval = 60.0
        return request
    }

    /// Parses and strictly validates the `rel="next"` cursor URL from an HTTP `Link` header.
    public static func parseNextPageURL(fromLinkHeader header: String?, allowedBaseURL: URL) -> URL? {
        guard let header, !header.isEmpty else { return nil }
        let segments = header.split(separator: ",")
        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard lower.contains("rel=\"next\"") || lower.contains("rel=next") else { continue }
            guard let start = trimmed.firstIndex(of: "<"),
                  let end = trimmed.firstIndex(of: ">"),
                  start < end else {
                continue
            }
            let rawURLString = String(trimmed[trimmed.index(after: start)..<end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let candidate = URL(string: rawURLString) else { continue }
            if isAllowedPaginationURL(candidate, allowedBaseURL: allowedBaseURL) {
                return candidate
            }
        }
        return nil
    }

    public static func isAllowedPaginationURL(_ url: URL, allowedBaseURL: URL) -> Bool {
        guard let candidateScheme = url.scheme?.lowercased(),
              let allowedScheme = allowedBaseURL.scheme?.lowercased(),
              candidateScheme == allowedScheme,
              let candidateHost = url.host?.lowercased(),
              let allowedHost = allowedBaseURL.host?.lowercased(),
              candidateHost == allowedHost,
              url.user == nil,
              url.password == nil else {
            return false
        }
        let path = url.path
        return path == "/api/models" || path.hasPrefix("/api/models/")
    }

    public func searchModelsPage(parameters: HFQueryParameters) async throws -> HFSearchPage {
        let apiURL = baseURL.appendingPathComponent("api/models")
        guard let url = parameters.buildURLComponents(baseURL: apiURL).url else {
            throw MLXStationError.invalidState("Invalid URL components for searchModelsPage")
        }
        return try await executeModelsPageRequest(url: url)
    }

    public func fetchNextPage(nextURL: URL) async throws -> HFSearchPage {
        guard Self.isAllowedPaginationURL(nextURL, allowedBaseURL: baseURL) else {
            throw MLXStationError.invalidState("Rejected untrusted pagination URL")
        }
        return try await executeModelsPageRequest(url: nextURL)
    }

    public func searchModels(
        query: String? = nil,
        author: String? = nil,
        limit: Int = 50
    ) async throws -> [HFModelCard] {
        let params = HFQueryParameters(
            filter: "mlx",
            search: query,
            author: author,
            sort: "downloads",
            direction: -1,
            limit: limit
        )
        let page = try await searchModelsPage(parameters: params)
        return page.models
    }

    public func fetchModelDetails(modelId: String) async throws -> HFModelCard {
        let apiURL = baseURL.appendingPathComponent("api/models").appendingPathComponent(modelId)
        var components = URLComponents(url: apiURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "blobs", value: "true")]

        guard let url = components.url else {
            throw MLXStationError.invalidState("Invalid model details URL for \(modelId)")
        }

        let request = await authorizedRequest(for: url, accept: "application/json")
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MLXStationError.downloadFailed("Non-HTTP response received from Hugging Face API")
        }

        try validateHTTPStatus(httpResponse.statusCode, data: data)
        return try decoder.decode(HFModelCard.self, from: data)
    }

    public func resolveDownloadURL(modelId: String, fileName: String, revision: String = "main") -> URL {
        baseURL
            .appendingPathComponent(modelId)
            .appendingPathComponent("resolve")
            .appendingPathComponent(revision)
            .appendingPathComponent(fileName)
    }

    public func fetchRawFile(modelId: String, fileName: String, revision: String = "main") async throws -> Data {
        let url = resolveDownloadURL(modelId: modelId, fileName: fileName, revision: revision)
        let request = await authorizedRequest(for: url)
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw MLXStationError.downloadFailed("Failed to fetch file \(fileName) from \(modelId)")
        }
        return data
    }

    private func executeModelsPageRequest(url: URL) async throws -> HFSearchPage {
        let request = await authorizedRequest(for: url, accept: "application/json")
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MLXStationError.downloadFailed("Non-HTTP response received from Hugging Face API")
        }

        try validateHTTPStatus(httpResponse.statusCode, data: data)
        let models = try decoder.decode([HFModelCard].self, from: data)
        let linkHeader = httpResponse.value(forHTTPHeaderField: "Link")
        let nextURL = Self.parseNextPageURL(fromLinkHeader: linkHeader, allowedBaseURL: baseURL)
        return HFSearchPage(models: models, nextPageURL: nextURL)
    }

    private func validateHTTPStatus(_ statusCode: Int, data: Data) throws {
        guard statusCode == 200 else {
            switch statusCode {
            case 401, 403:
                throw MLXStationError.downloadFailed("Access denied (HTTP \(statusCode)). Check your Hugging Face token for gated models.")
            case 429:
                throw MLXStationError.downloadFailed("Rate limit exceeded (HTTP 429). Please wait a moment and retry.")
            default:
                let errorText = String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)"
                throw MLXStationError.downloadFailed("Hugging Face API returned error \(statusCode): \(errorText)")
            }
        }
    }
}
