import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Rerank & Knowledge Base API Tests")
struct RerankAndKnowledgeBaseTests {

    @Test func testRerankEndpointOrdersByRelevanceAndRespectsTopN() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: MockInferenceEngine(tokensToEmit: [])
        )
        let app = server.buildApplication()

        let payload = """
        {
          "model": "bge-reranker-local",
          "query": "persistent disk KV cache SHA-256",
          "documents": [
            "Baking sourdough bread requires flour, water, salt, and starter.",
            "Persistent disk KV cache uses SHA-256 keys and LRU eviction for long prompts.",
            "Local cache strategies can help speed up repeated inference."
          ],
          "top_n": 2,
          "return_documents": true
        }
        """

        try await app.test(.router) { client in
            var headers = HTTPFields()
            headers[.contentType] = "application/json"

            let response = try await client.execute(
                uri: "/v1/rerank",
                method: .post,
                headers: headers,
                body: ByteBuffer(string: payload)
            )
            #expect(response.status == .ok)
            let decoded = try JSONDecoder().decode(RerankResponse.self, from: response.body)
            #expect(decoded.results.count == 2)
            #expect(decoded.results[0].index == 1)
            #expect(decoded.results[0].relevanceScore >= decoded.results[1].relevanceScore)
            #expect(decoded.results[0].document?.text.contains("SHA-256") == true)
        }

        await daemon.shutdown()
    }

    @Test func testSecurityRoleClassificationForRerankVsKnowledgeBase() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let securityConfig = SecurityConfiguration(
            requireAuthOnLocalhost: true,
            exposeToNetwork: false,
            tokenValidator: { token in
                if token == "admin-token" { return .admin }
                if token == "infer-token" { return .inference }
                return .none
            }
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            securityConfiguration: securityConfig,
            daemon: daemon,
            engine: MockInferenceEngine(tokensToEmit: [])
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            // Inference token CAN call /v1/rerank
            var inferHeaders = HTTPFields()
            inferHeaders[.contentType] = "application/json"
            inferHeaders[.authorization] = "Bearer infer-token"
            let rerankRes = try await client.execute(
                uri: "/v1/rerank",
                method: .post,
                headers: inferHeaders,
                body: ByteBuffer(string: "{\"model\":\"reranker\",\"query\":\"test\",\"documents\":[\"test doc\"]}")
            )
            #expect(rerankRes.status == .ok)

            // Inference token MUST get 403 on /api/kb/collections
            let forbiddenRes = try await client.execute(
                uri: "/api/kb/collections",
                method: .get,
                headers: inferHeaders
            )
            #expect(forbiddenRes.status == .forbidden)

            // Admin token full CRUD + query lifecycle
            var adminHeaders = HTTPFields()
            adminHeaders[.contentType] = "application/json"
            adminHeaders[.authorization] = "Bearer admin-token"

            let createRes = try await client.execute(
                uri: "/api/kb/collections",
                method: .post,
                headers: adminHeaders,
                body: ByteBuffer(string: "{\"name\":\"manual\",\"description\":\"Product manual\"}")
            )
            #expect(createRes.status == .created)

            let addRes = try await client.execute(
                uri: "/api/kb/collections/manual/documents",
                method: .post,
                headers: adminHeaders,
                body: ByteBuffer(string: "{\"filename\":\"guide.md\",\"content\":\"# Setup\\nEnable persistent disk KV cache in settings.\"}")
            )
            #expect(addRes.status == .ok)

            let queryRes = try await client.execute(
                uri: "/api/kb/collections/manual/query",
                method: .post,
                headers: adminHeaders,
                body: ByteBuffer(string: "{\"query\":\"disk KV cache\",\"top_k\":3}")
            )
            #expect(queryRes.status == .ok)
            let queryBody = String(buffer: queryRes.body)
            #expect(queryBody.contains("guide.md"))

            let deleteRes = try await client.execute(
                uri: "/api/kb/collections/manual",
                method: .delete,
                headers: adminHeaders
            )
            #expect(deleteRes.status == .ok)
        }

        await daemon.shutdown()
    }
}
