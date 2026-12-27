import Foundation
import Hummingbird
import HTTPTypes
import NIOCore

public struct CORSMiddleware: RouterMiddleware {
    public typealias Context = MLXRequestContext

    private let allowedOrigins: [String]
    private static let allowedMethodsValue = "GET, POST, PUT, DELETE, OPTIONS"
    private static let allowedHeadersValue = "Content-Type, Authorization, X-Requested-With, anthropic-version, x-api-key, x-client-app"

    public init(allowedOrigins: [String] = []) {
        self.allowedOrigins = allowedOrigins
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "*" }
    }

    public func handle(
        _ request: Request,
        context: MLXRequestContext,
        next: (Request, MLXRequestContext) async throws -> Response
    ) async throws -> Response {
        let originHeader = request.headers[HTTPField.Name("Origin")!]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let originAllowed = originHeader.map { isOriginAllowed($0) } ?? false

        if request.method == .options {
            if originHeader != nil && !originAllowed {
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                headers[HTTPField.Name("Vary")!] = "Origin"
                return Response(
                    status: .forbidden,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Origin not allowed\"}"))
                )
            }

            var headers = HTTPFields()
            if let origin = originHeader, originAllowed {
                headers[.accessControlAllowOrigin] = origin
            }
            headers[.accessControlAllowMethods] = Self.allowedMethodsValue
            headers[.accessControlAllowHeaders] = Self.allowedHeadersValue
            headers[HTTPField.Name("Vary")!] = "Origin"
            return Response(status: .noContent, headers: headers, body: .init())
        }

        var response = try await next(request, context)
        if let origin = originHeader, originAllowed {
            response.headers[.accessControlAllowOrigin] = origin
        }
        response.headers[.accessControlAllowMethods] = Self.allowedMethodsValue
        response.headers[.accessControlAllowHeaders] = Self.allowedHeadersValue
        response.headers[HTTPField.Name("Vary")!] = "Origin"
        return response
    }

    public func isOriginAllowed(_ origin: String) -> Bool {
        guard let parsed = URL(string: origin),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host?.lowercased() else {
            return false
        }

        // Loopback origins are permitted on any port by default
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" {
            return true
        }

        let normalizedOrigin = normalizeOrigin(parsed)
        for candidate in allowedOrigins {
            if candidate.caseInsensitiveCompare(origin) == .orderedSame {
                return true
            }
            if let candidateURL = URL(string: candidate),
               let candidateNorm = normalizeOrigin(candidateURL),
               candidateNorm == normalizedOrigin {
                return true
            }
        }
        return false
    }

    private func normalizeOrigin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}
