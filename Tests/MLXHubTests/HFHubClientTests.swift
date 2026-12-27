import Testing
import Foundation
@testable import MLXHub
@testable import MLXCore

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        guard let handler = MockURLProtocol.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("HFHubClient Tests", .serialized)
struct HFHubClientTests {

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("searchModels passes correct parameters and parses results")
    func testSearchModels() async throws {
        let mockJSON = """
        [
            {
                "id": "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
                "author": "mlx-community",
                "downloads": 12500,
                "likes": 340,
                "tags": ["mlx", "4bit", "qwen2", "code"],
                "pipeline_tag": "text-generation"
            },
            {
                "id": "mlx-community/Llama-3.2-3B-Instruct-8bit",
                "author": "mlx-community",
                "downloads": 8900,
                "likes": 210,
                "tags": ["mlx", "8bit", "llama"],
                "pipeline_tag": "text-generation"
            }
        ]
        """.data(using: .utf8)!

        var capturedURL: URL?
        MockURLProtocol.requestHandler = { request in
            capturedURL = request.url
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, mockJSON)
        }

        let session = makeMockSession()
        let client = HFHubClient(session: session)

        let models = try await client.searchModels(query: "qwen", author: "mlx-community", limit: 20)

        #expect(capturedURL != nil)
        let query = capturedURL?.query ?? ""
        #expect(query.contains("filter=mlx"))
        #expect(query.contains("search=qwen"))
        #expect(query.contains("author=mlx-community"))
        #expect(query.contains("limit=20"))

        #expect(models.count == 2)
        #expect(models[0].id == "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit")
        #expect(models[0].author == "mlx-community")
        #expect(models[0].downloads == 12500)
        #expect(models[0].quantization == "4bit")
        #expect(models[0].architecture?.contains("qwen") == true)

        #expect(models[1].id == "mlx-community/Llama-3.2-3B-Instruct-8bit")
        #expect(models[1].quantization == "8bit")
        #expect(models[1].architecture?.contains("llama") == true)
    }

    @Test("fetchModelDetails parses siblings and computes total size")
    func testFetchModelDetails() async throws {
        let mockDetailsJSON = """
        {
            "id": "mlx-community/Qwen2.5-7B-4bit",
            "author": "mlx-community",
            "downloads": 5000,
            "likes": 120,
            "tags": ["mlx", "4bit"],
            "siblings": [
                {
                    "rfilename": "config.json",
                    "size": 650
                },
                {
                    "rfilename": "model.safetensors",
                    "size": 4200000000,
                    "lfs": {
                        "sha256": "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
                        "size": 4200000000
                    }
                },
                {
                    "rfilename": "tokenizer.json",
                    "size": 2500000
                }
            ]
        }
        """.data(using: .utf8)!

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, mockDetailsJSON)
        }

        let session = makeMockSession()
        let client = HFHubClient(session: session)

        let details = try await client.fetchModelDetails(modelId: "mlx-community/Qwen2.5-7B-4bit")

        #expect(details.id == "mlx-community/Qwen2.5-7B-4bit")
        #expect(details.siblings.count == 3)
        #expect(details.totalSizeBytes == 650 + 4200000000 + 2500000)
        #expect(details.quantization == "4bit")
    }

    @Test("HFHubClient attaches Bearer token only on base host and strips on external redirect")
    func testHFTokenHostScoping() async throws {
        var capturedAuthHeader: String?
        MockURLProtocol.requestHandler = { request in
            capturedAuthHeader = request.value(forHTTPHeaderField: "Authorization")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, "[]".data(using: .utf8)!)
        }

        let session = makeMockSession()
        let client = HFHubClient(session: session, tokenProvider: { "hf_secret_abc" })

        _ = try await client.searchModels(query: "llama")
        #expect(capturedAuthHeader == "Bearer hf_secret_abc")

        let externalReq = await client.authorizedRequest(for: URL(string: "https://cdn-lfs.example.com/file.bin")!)
        #expect(externalReq.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("HFQueryParameters clamps limits, appends pipeline_tag and additional filters, and strips control chars")
    func testQueryParametersSanitizationAndClamping() {
        let tooLarge = HFQueryParameters(
            filter: "mlx",
            additionalFilters: ["4bit", "  \u{0007}vision\n"],
            pipelineTag: "image-text-to-text\u{0000}",
            search: "qwen\r\n",
            author: "mlx-community\t",
            sort: "trendingScore",
            direction: 0,
            limit: 99999
        )
        let components = tooLarge.buildURLComponents()
        let items = components.queryItems ?? []
        #expect(items.filter { $0.name == "filter" }.map(\.value) == ["mlx", "4bit", "vision"])
        #expect(items.first(where: { $0.name == "pipeline_tag" })?.value == "image-text-to-text")
        #expect(items.first(where: { $0.name == "search" })?.value == "qwen")
        #expect(items.first(where: { $0.name == "author" })?.value == "mlx-community")
        #expect(items.first(where: { $0.name == "sort" })?.value == "trendingScore")
        #expect(items.first(where: { $0.name == "direction" })?.value == "1")
        #expect(items.first(where: { $0.name == "limit" })?.value == "1000")

        let tooSmall = HFQueryParameters(limit: -5)
        #expect(tooSmall.limit == HFQueryParameters.minLimit)
    }

    @Test("parseNextPageURL enforces same scheme, host, no userinfo, and /api/models path")
    func testPaginationURLSSRFProtection() {
        let base = URL(string: "https://huggingface.co")!

        let validLink = "<https://huggingface.co/api/models?filter=mlx&cursor=abc123>; rel=\"next\""
        let parsed = HFHubClient.parseNextPageURL(fromLinkHeader: validLink, allowedBaseURL: base)
        #expect(parsed?.absoluteString == "https://huggingface.co/api/models?filter=mlx&cursor=abc123")

        let evilHost = "<https://evil.example.com/api/models?cursor=abc>; rel=\"next\""
        #expect(HFHubClient.parseNextPageURL(fromLinkHeader: evilHost, allowedBaseURL: base) == nil)

        let httpDowngrade = "<http://huggingface.co/api/models?cursor=abc>; rel=\"next\""
        #expect(HFHubClient.parseNextPageURL(fromLinkHeader: httpDowngrade, allowedBaseURL: base) == nil)

        let userinfoAttack = "<https://attacker@huggingface.co/api/models?cursor=abc>; rel=\"next\""
        #expect(HFHubClient.parseNextPageURL(fromLinkHeader: userinfoAttack, allowedBaseURL: base) == nil)

        let wrongPath = "<https://huggingface.co/api/datasets?cursor=abc>; rel=\"next\""
        #expect(HFHubClient.parseNextPageURL(fromLinkHeader: wrongPath, allowedBaseURL: base) == nil)
    }

    @Test("searchModelsPage parses Link header and fetchNextPage rejects untrusted URLs")
    func testSearchModelsPageAndPagination() async throws {
        var callCount = 0
        MockURLProtocol.requestHandler = { request in
            callCount += 1
            if callCount == 1 {
                let body = """
                [{"id":"mlx-community/Model-A-4bit","downloads":500,"likes":10,"tags":["mlx","4bit"]}]
                """.data(using: .utf8)!
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "application/json",
                        "Link": "<https://huggingface.co/api/models?filter=mlx&cursor=page2>; rel=\"next\""
                    ]
                )!
                return (response, body)
            } else {
                let body = """
                [{"id":"mlx-community/Model-B-8bit","downloads":300,"likes":5,"tags":["mlx","8bit"]}]
                """.data(using: .utf8)!
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, body)
            }
        }

        let client = HFHubClient(session: makeMockSession())
        let page1 = try await client.searchModelsPage(parameters: HFQueryParameters(limit: 50))
        #expect(page1.models.count == 1)
        #expect(page1.models[0].id == "mlx-community/Model-A-4bit")
        let nextURL = try #require(page1.nextPageURL)

        let page2 = try await client.fetchNextPage(nextURL: nextURL)
        #expect(page2.models.count == 1)
        #expect(page2.models[0].id == "mlx-community/Model-B-8bit")
        #expect(page2.nextPageURL == nil)

        await #expect(throws: MLXStationError.self) {
            _ = try await client.fetchNextPage(nextURL: URL(string: "https://evil.example.com/api/models?cursor=x")!)
        }
    }

    @Test("HFModelCard decodes gated variants, safetensors parameter count, categories and size estimates")
    func testModelCardMetadataAndClassification() throws {
        let json = """
        [
            {
                "id": "mlx-community/Qwen2.5-VL-7B-Instruct-4bit",
                "downloads": 12000,
                "likes": 300,
                "tags": ["mlx", "4bit", "mlx-vlm"],
                "pipeline_tag": "image-text-to-text",
                "trendingScore": 42.5,
                "lastModified": "2026-01-15T10:30:00.000Z",
                "gated": "auto",
                "safetensors": { "total": 8290000000 }
            },
            {
                "id": "mlx-community/DeepSeek-R1-Distill-Qwen-14B-4bit",
                "downloads": 9000,
                "likes": 250,
                "tags": ["mlx", "4bit", "reasoning"],
                "gated": "manual"
            },
            {
                "id": "mlx-community/Llama-3.2-3B-Instruct-4bit",
                "downloads": 8000,
                "likes": 180,
                "tags": ["mlx", "4bit"],
                "gated": false
            },
            {
                "id": "mlx-community/bge-large-en-v1.5-4bit",
                "downloads": 5000,
                "likes": 90,
                "tags": ["mlx", "4bit", "embeddings"],
                "pipeline_tag": "feature-extraction",
                "gated": true
            },
            {
                "id": "mlx-community/whisper-large-v3-turbo",
                "downloads": 15000,
                "likes": 400,
                "tags": ["mlx", "audio"],
                "pipeline_tag": "automatic-speech-recognition"
            },
            {
                "id": "mlx-community/Qwen2.5-Math-7B-Instruct-8bit",
                "downloads": 2000,
                "likes": 40,
                "tags": ["mlx", "8bit", "math"]
            }
        ]
        """.data(using: .utf8)!

        let cards = try JSONDecoder().decode([HFModelCard].self, from: json)
        #expect(cards.count == 6)

        let vlm = cards[0]
        #expect(vlm.isGated == true)
        #expect(vlm.trendingScore == 42.5)
        #expect(vlm.lastModifiedDate != nil)
        #expect(vlm.parameterCount == 8_290_000_000)
        #expect(vlm.categories.contains(.vision))
        #expect(vlm.modelFamily == .qwen)
        #expect(vlm.isEstimatedSize == true)
        #expect(vlm.estimatedSizeBytes > 4_000_000_000)
        #expect(vlm.huggingfaceURL?.host == "huggingface.co")

        #expect(cards[1].isGated == true)
        #expect(cards[1].categories.contains(.reasoning))
        #expect(cards[1].modelFamily == .deepseek)

        #expect(cards[2].isGated == false)
        #expect(cards[2].categories.contains(.smallFast))
        #expect(cards[2].modelFamily == .llama)

        #expect(cards[3].isGated == true)
        #expect(cards[3].categories.contains(.embeddings))

        #expect(cards[4].categories.contains(.audio))
        #expect(cards[4].modelFamily == .whisper)

        #expect(cards[5].categories.contains(.math))
        #expect(cards[5].quantization == "8bit")

        let unsafeCard = HFModelCard(id: "../etc/passwd")
        #expect(unsafeCard.huggingfaceURL == nil)
    }

    @Test("HFModelCard detects uncensored variants by id, tags, and abliterated markers")
    func testUncensoredCategoryDetection() throws {
        let byId = HFModelCard(id: "mlx-community/Llama-3.1-8B-Instruct-uncensored-4bit", tags: ["mlx", "4bit"])
        #expect(byId.categories.contains(.uncensored))
        #expect(byId.primaryCategory == .uncensored)

        let byAbliteratedId = HFModelCard(id: "mlx-community/Qwen2.5-7B-Instruct-abliterated-4bit", tags: ["mlx", "4bit"])
        #expect(byAbliteratedId.categories.contains(.uncensored))

        let byDolphinId = HFModelCard(id: "mlx-community/dolphin-mistral-7b-4bit", tags: ["mlx", "4bit"])
        #expect(byDolphinId.categories.contains(.uncensored))

        let byTag = HFModelCard(id: "mlx-community/Some-Model-7B-4bit", tags: ["mlx", "4bit", "uncensored"])
        #expect(byTag.categories.contains(.uncensored))

        let clean = HFModelCard(id: "mlx-community/Llama-3.1-8B-Instruct-4bit", tags: ["mlx", "4bit"])
        #expect(!clean.categories.contains(.uncensored))
        #expect(clean.primaryCategory != .uncensored)

        #expect(HFModelCategory.uncensored.defaultSearchHint == "uncensored")
    }
}
