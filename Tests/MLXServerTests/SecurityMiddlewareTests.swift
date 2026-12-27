import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Security Middleware & Hardened CORS Tests")
struct SecurityMiddlewareTests {

    private func makeSecuredServer(
        exposeToNetwork: Bool = false,
        requireAuthOnLocalhost: Bool = true,
        allowedOrigins: [String] = []
    ) async throws -> (APIServer, MLXDaemon) {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let security = SecurityConfiguration(
            requireAuthOnLocalhost: requireAuthOnLocalhost,
            exposeToNetwork: exposeToNetwork,
            allowedOrigins: allowedOrigins,
            tokenValidator: { token in
                if SecretStore.timingSafeEquals(token, "admin-secret-token") { return .admin }
                if SecretStore.timingSafeEquals(token, "inference-secret-token") { return .inference }
                return .none
            }
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434, exposeToNetwork: exposeToNetwork),
            securityConfiguration: security,
            daemon: daemon,
            engine: MockInferenceEngine()
        )
        return (server, daemon)
    }

    @Test func testAuthenticationAndRoleBasedAccessControl() async throws {
        let (server, daemon) = try await makeSecuredServer(requireAuthOnLocalhost: true)
        let app = server.buildApplication()

        try await app.test(.router) { client in
            // Public health endpoints remain accessible without auth
            let versionResp = try await client.execute(uri: "/api/version", method: .get)
            #expect(versionResp.status == .ok)

            // Missing token -> 401
            let unauthResp = try await client.execute(uri: "/v1/models", method: .get)
            #expect(unauthResp.status == .unauthorized)

            // Invalid token -> 401
            var badHeaders = HTTPFields()
            badHeaders[.authorization] = "Bearer wrong-token"
            let badResp = try await client.execute(uri: "/v1/models", method: .get, headers: badHeaders)
            #expect(badResp.status == .unauthorized)

            // Inference key allowed on /v1/models, denied (403) on admin endpoints
            var infHeaders = HTTPFields()
            infHeaders[HTTPField.Name("x-api-key")!] = "inference-secret-token"
            let infModels = try await client.execute(uri: "/v1/models", method: .get, headers: infHeaders)
            #expect(infModels.status == .ok)

            let infAdminDenied = try await client.execute(uri: "/api/storage", method: .get, headers: infHeaders)
            #expect(infAdminDenied.status == .forbidden)

            let infDeleteDenied = try await client.execute(uri: "/api/delete", method: .delete, headers: infHeaders)
            #expect(infDeleteDenied.status == .forbidden)

            // Admin key allowed on admin endpoints
            var adminHeaders = HTTPFields()
            adminHeaders[.authorization] = "Bearer admin-secret-token"
            let adminStorage = try await client.execute(uri: "/api/storage", method: .get, headers: adminHeaders)
            #expect(adminStorage.status == .ok)
        }

        await daemon.shutdown()
    }

    @Test func testExposeToNetworkEnforcesAuthEvenIfLocalhostToggleOff() async throws {
        let (server, daemon) = try await makeSecuredServer(
            exposeToNetwork: true,
            requireAuthOnLocalhost: false
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let unauth = try await client.execute(uri: "/v1/models", method: .get)
            #expect(unauth.status == .unauthorized)
        }

        await daemon.shutdown()
    }

    @Test func testDNSRebindingHostValidation() async throws {
        let middleware = SecurityMiddleware(configuration: SecurityConfiguration())
        #expect(middleware.isHostAllowed("localhost") == true)
        #expect(middleware.isHostAllowed("127.0.0.1:11434") == true)
        #expect(middleware.isHostAllowed("[::1]:11434") == true)
        #expect(middleware.isHostAllowed("evil.attacker.com:11434") == false)

        let (server, daemon) = try await makeSecuredServer(requireAuthOnLocalhost: false)
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var evilHostHeaders = HTTPFields()
            evilHostHeaders[HTTPField.Name("Host")!] = "evil.attacker.com:11434"
            let evilResp = try await client.execute(uri: "/v1/models", method: .get, headers: evilHostHeaders)
            #expect(evilResp.status == .forbidden)

            var localHostHeaders = HTTPFields()
            localHostHeaders[HTTPField.Name("Host")!] = "127.0.0.1:11434"
            let localResp = try await client.execute(uri: "/v1/models", method: .get, headers: localHostHeaders)
            #expect(localResp.status == .ok)
        }

        await daemon.shutdown()
    }

    @Test func testHardenedCORSRejectsUntrustedOriginAndEchoesAllowedOrigin() async throws {
        let (server, daemon) = try await makeSecuredServer(
            requireAuthOnLocalhost: false,
            allowedOrigins: ["https://studio.local:8443"]
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var evilOrigin = HTTPFields()
            evilOrigin[HTTPField.Name("Origin")!] = "https://malicious.site"
            let preflightEvil = try await client.execute(uri: "/v1/models", method: .options, headers: evilOrigin)
            #expect(preflightEvil.status == .forbidden)
            #expect(preflightEvil.headers[.accessControlAllowOrigin] == nil)

            let getEvil = try await client.execute(uri: "/v1/models", method: .get, headers: evilOrigin)
            #expect(getEvil.status == .ok)
            #expect(getEvil.headers[.accessControlAllowOrigin] == nil)

            var allowedCustom = HTTPFields()
            allowedCustom[HTTPField.Name("Origin")!] = "https://studio.local:8443"
            let preflightCustom = try await client.execute(uri: "/v1/models", method: .options, headers: allowedCustom)
            #expect(preflightCustom.status == .noContent)
            #expect(preflightCustom.headers[.accessControlAllowOrigin] == "https://studio.local:8443")
            #expect(preflightCustom.headers[HTTPField.Name("Vary")!] == "Origin")
        }

        await daemon.shutdown()
    }
}
