import Foundation
import Darwin
import Hummingbird
import HTTPTypes
import NIOCore

public struct SecurityMiddleware: RouterMiddleware {
    public typealias Context = MLXRequestContext

    private let configuration: SecurityConfiguration

    public init(configuration: SecurityConfiguration) {
        self.configuration = configuration
    }

    public func handle(
        _ request: Request,
        context: MLXRequestContext,
        next: (Request, MLXRequestContext) async throws -> Response
    ) async throws -> Response {
        // 1. DNS Rebinding protection via Host / :authority validation
        if let rawHost = request.headers[HTTPField.Name("Host")!] ?? request.head.authority, !isHostAllowed(rawHost) {
            return jsonError(status: .forbidden, message: "Forbidden Host header")
        }

        let path = request.uri.path

        // 2. Public health & discovery endpoints
        if request.method == .get && (path == "/" || path == "/api/version") {
            return try await next(request, context)
        }

        // 3. Extract Bearer or x-api-key credentials
        let extractedToken = extractToken(from: request)
        var resolvedRole: APIKeyRole = .none
        if let token = extractedToken, let validator = configuration.tokenValidator {
            resolvedRole = await validator(token)
        }

        var updatedContext = context
        updatedContext.authenticatedRole = resolvedRole

        if configuration.isAuthRequired {
            guard resolvedRole != .none else {
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                headers[HTTPField.Name("WWW-Authenticate")!] = "Bearer"
                return Response(
                    status: .unauthorized,
                    headers: headers,
                    body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Unauthorized\"}"))
                )
            }

            if Self.isAdminEndpoint(path: path) && !resolvedRole.canAccessAdmin {
                return jsonError(status: .forbidden, message: "Insufficient permissions for administrative endpoint")
            }

            if !resolvedRole.canAccessInference {
                return jsonError(status: .forbidden, message: "Insufficient permissions")
            }
        }

        return try await next(request, updatedContext)
    }

    public static func isAdminEndpoint(path: String) -> Bool {
        let adminPrefixes = [
            "/api/delete",
            "/api/storage",
            "/api/benchmarks",
            "/api/ps",
            "/api/stats",
            "/api/pull",
            "/api/hardware",
            "/api/models/convert",
            "/api/inspector",
            "/api/routing",
            "/api/kb",
            "/api/lora"
        ]
        return adminPrefixes.contains { prefix in
            path == prefix || path.hasPrefix(prefix + "/")
        }
    }

    private func extractToken(from request: Request) -> String? {
        if let auth = request.headers[.authorization] {
            let trimmed = auth.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let token = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty { return token }
            }
        }
        if let apiKeyHeader = request.headers[HTTPField.Name("x-api-key")!] {
            let trimmed = apiKeyHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    public func isHostAllowed(_ rawHost: String) -> Bool {
        let host = stripPort(from: rawHost.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        guard !host.isEmpty else { return false }

        let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
        if loopbackHosts.contains(host) {
            return true
        }

        for configured in configuration.allowedHosts {
            let normalized = stripPort(from: configured.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
            if !normalized.isEmpty && normalized == host {
                return true
            }
        }

        if configuration.exposeToNetwork {
            let lanAddresses = Self.localInterfaceAddresses()
            if lanAddresses.contains(host) {
                return true
            }
            if let localHostname = Host.current().localizedName?.lowercased(),
               (host == localHostname || host == "\(localHostname).local") {
                return true
            }
        }

        return false
    }

    private func stripPort(from hostHeader: String) -> String {
        if hostHeader.hasPrefix("[") {
            if let closeBracket = hostHeader.firstIndex(of: "]") {
                return String(hostHeader[...closeBracket])
            }
            return hostHeader
        }
        let parts = hostHeader.split(separator: ":")
        if parts.count == 2, Int(parts[1]) != nil {
            return String(parts[0])
        }
        return hostHeader
    }

    private static func localInterfaceAddresses() -> Set<String> {
        var addresses = Set<String>()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return addresses
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            if let addr = current.pointee.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                if family == AF_INET || family == AF_INET6 {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let length = socklen_t(addr.pointee.sa_len)
                    if getnameinfo(addr, length, &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname).lowercased()
                        let cleanIP = ip.split(separator: "%").first.map(String.init) ?? ip
                        addresses.insert(cleanIP)
                        if family == AF_INET6 {
                            addresses.insert("[\(cleanIP)]")
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return addresses
    }

    private func jsonError(status: HTTPResponse.Status, message: String) -> Response {
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        let escaped = message.replacingOccurrences(of: "\"", with: "\\\"")
        return Response(
            status: status,
            headers: headers,
            body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"\(escaped)\"}"))
        )
    }
}
