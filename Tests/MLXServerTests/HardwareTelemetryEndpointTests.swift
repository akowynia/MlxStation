import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Hardware Telemetry Endpoint Tests")
struct HardwareTelemetryEndpointTests {

    @Test("GET /api/telemetry/hardware returns valid hardware and inference JSON")
    func testHardwareTelemetryEndpoint() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: MockInferenceEngine()
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let response = try await client.execute(uri: "/api/telemetry/hardware?avg=15", method: .get)
            #expect(response.status == .ok)

            struct Payload: Codable {
                let telemetry: AppleSiliconTelemetrySnapshot
                let inference: InferenceDTO
                struct InferenceDTO: Codable {
                    let active_model: String?
                    let loaded_models_count: Int
                    let active_requests: Int
                    let status: String
                }
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(Payload.self, from: response.body)
            #expect(decoded.telemetry.totalCores >= 1)
            #expect(decoded.telemetry.memory.totalBytes > 0)
            #expect(decoded.telemetry.power.averagingWindowSeconds == 15.0)
            #expect(decoded.inference.status == "unloaded")
        }

        await daemon.shutdown()
    }

    @Test("GET /api/telemetry/hardware enforces bearer auth when exposed to network")
    func testHardwareTelemetryEndpointSecurity() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let secConfig = SecurityConfiguration(
            exposeToNetwork: true,
            tokenValidator: { token in
                token == "secret-infer-key" ? .inference : .none
            }
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434, exposeToNetwork: true),
            securityConfiguration: secConfig,
            daemon: daemon,
            engine: MockInferenceEngine()
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            let unauthorized = try await client.execute(uri: "/api/telemetry/hardware", method: .get)
            #expect(unauthorized.status == .unauthorized)

            var authHeaders = HTTPFields()
            authHeaders[.authorization] = "Bearer secret-infer-key"
            let authorized = try await client.execute(
                uri: "/api/telemetry/hardware",
                method: .get,
                headers: authHeaders
            )
            #expect(authorized.status == .ok)
        }

        await daemon.shutdown()
    }
}
