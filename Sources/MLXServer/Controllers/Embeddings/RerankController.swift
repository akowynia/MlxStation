import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

// MARK: - Cohere / Jina Compatible DTOs

public enum RerankDocumentInput: Decodable, Sendable {
    case text(String)
    case object(text: String)

    public var stringValue: String {
        switch self {
        case .text(let s): return s
        case .object(let text): return text
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let plain = try? container.decode(String.self) {
            self = .text(plain)
            return
        }
        let dict = try container.decode([String: String].self)
        if let text = dict["text"] {
            self = .object(text: text)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Document entry must be a string or an object containing a 'text' field"
        )
    }
}

public struct RerankRequest: Decodable, Sendable {
    public let model: String
    public let query: String
    public let documents: [RerankDocumentInput]
    public let topN: Int?
    public let returnDocuments: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case query
        case documents
        case topN = "top_n"
        case returnDocuments = "return_documents"
    }
}

public struct RerankDocumentText: Codable, Sendable, Equatable {
    public let text: String
}

public struct RerankResultItem: Codable, Sendable, Equatable {
    public let index: Int
    public let relevanceScore: Double
    public let document: RerankDocumentText?

    enum CodingKeys: String, CodingKey {
        case index
        case relevanceScore = "relevance_score"
        case document
    }
}

public struct RerankAPIVersion: Codable, Sendable, Equatable {
    public let version: String
}

public struct RerankBilledUnits: Codable, Sendable, Equatable {
    public let searchUnits: Int

    enum CodingKeys: String, CodingKey {
        case searchUnits = "search_units"
    }
}

public struct RerankMeta: Codable, Sendable, Equatable {
    public let apiVersion: RerankAPIVersion
    public let billedUnits: RerankBilledUnits

    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version"
        case billedUnits = "billed_units"
    }
}

public struct RerankResponse: Codable, Sendable, Equatable {
    public let id: String
    public let model: String
    public let results: [RerankResultItem]
    public let meta: RerankMeta
}

// MARK: - Controller

public struct RerankController: Sendable {
    private let modelResolver: ModelResolver
    private let storagePoolManager: StoragePoolManager
    private let embeddingEngine: any EmbeddingEngine

    public init(
        modelResolver: ModelResolver,
        storagePoolManager: StoragePoolManager,
        embeddingEngine: any EmbeddingEngine
    ) {
        self.modelResolver = modelResolver
        self.storagePoolManager = storagePoolManager
        self.embeddingEngine = embeddingEngine
    }

    public func handleRerank(request: Request, context: MLXRequestContext) async throws -> Response {
        let req = try await request.decode(as: RerankRequest.self, context: context)
        let model = req.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = req.query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !model.isEmpty else {
            return errorJSON(status: .badRequest, message: "Field 'model' must not be empty")
        }
        guard !query.isEmpty else {
            return errorJSON(status: .badRequest, message: "Field 'query' must not be empty")
        }

        let responseId = "rerank-\(UUID().uuidString.prefix(12))"
        let includeDocs = req.returnDocuments ?? true

        if req.documents.isEmpty {
            let emptyResp = RerankResponse(
                id: responseId,
                model: model,
                results: [],
                meta: RerankMeta(
                    apiVersion: RerankAPIVersion(version: "1"),
                    billedUnits: RerankBilledUnits(searchUnits: 1)
                )
            )
            return try encodeJSON(status: .ok, payload: emptyResp)
        }

        let docTexts = req.documents.map(\.stringValue)
        let scores = await computeRelevanceScores(model: model, query: query, documents: docTexts)

        var items: [RerankResultItem] = scores.enumerated().map { (idx, score) in
            RerankResultItem(
                index: idx,
                relevanceScore: score,
                document: includeDocs ? RerankDocumentText(text: docTexts[idx]) : nil
            )
        }
        items.sort {
            if abs($0.relevanceScore - $1.relevanceScore) > 1e-9 {
                return $0.relevanceScore > $1.relevanceScore
            }
            return $0.index < $1.index
        }

        if let topN = req.topN, topN > 0 {
            items = Array(items.prefix(topN))
        }

        let response = RerankResponse(
            id: responseId,
            model: model,
            results: items,
            meta: RerankMeta(
                apiVersion: RerankAPIVersion(version: "1"),
                billedUnits: RerankBilledUnits(searchUnits: 1)
            )
        )
        return try encodeJSON(status: .ok, payload: response)
    }

    private func computeRelevanceScores(model: String, query: String, documents: [String]) async -> [Double] {
        let lexicalScores = Self.computeLexicalScores(query: query, documents: documents)

        // Attempt neural cross-encoder / embedding scoring if the model is installed locally.
        if let resolved = try? await modelResolver.resolve(modelName: model),
           let modelURL = try? await storagePoolManager.resolveModelPath(modelId: resolved.targetModelId) {
            do {
                let result = try await embeddingEngine.embed(
                    texts: [query] + documents,
                    modelURL: modelURL,
                    modelId: resolved.targetModelId
                )
                let vectors = result.embeddings
                if vectors.count == documents.count + 1 {
                    let queryVec = VectorMath.normalizeL2(vectors[0])
                    var combined: [Double] = []
                    combined.reserveCapacity(documents.count)
                    for idx in 0..<documents.count {
                        let docVec = VectorMath.normalizeL2(vectors[idx + 1])
                        let cosine = Double(VectorMath.dotProduct(queryVec, docVec))
                        let normalizedNeural = max(0.0, min(1.0, (cosine + 1.0) * 0.5))
                        let blended = 0.85 * normalizedNeural + 0.15 * lexicalScores[idx]
                        combined.append(blended)
                    }
                    return combined
                }
            } catch {
                // Gracefully fall back to deterministic lexical scoring below.
            }
        }

        return lexicalScores
    }

    /// Deterministic BM25-inspired lexical + bigram overlap scoring normalized to [0, 1].
    public static func computeLexicalScores(query: String, documents: [String]) -> [Double] {
        let queryTokens = VectorMath.tokenize(query)
        let querySet = Set(queryTokens)
        guard !querySet.isEmpty, !documents.isEmpty else {
            return Array(repeating: 0.0, count: documents.count)
        }

        var queryBigrams = Set<String>()
        if queryTokens.count >= 2 {
            for i in 0..<(queryTokens.count - 1) {
                queryBigrams.insert("\(queryTokens[i]) \(queryTokens[i + 1])")
            }
        }

        let tokenizedDocs = documents.map { VectorMath.tokenize($0) }
        let docCount = Double(documents.count)
        let avgDocLen = max(1.0, Double(tokenizedDocs.reduce(0) { $0 + $1.count }) / docCount)

        // Document frequency for IDF.
        var df: [String: Int] = [:]
        for docTokens in tokenizedDocs {
            let unique = Set(docTokens)
            for term in querySet where unique.contains(term) {
                df[term, default: 0] += 1
            }
        }

        let k1 = 1.5
        let b = 0.75
        let queryLower = query.lowercased()

        let rawScores: [Double] = tokenizedDocs.enumerated().map { (idx, docTokens) in
            let docLen = Double(docTokens.count)
            guard docLen > 0 else { return 0.0 }
            var tf: [String: Int] = [:]
            for t in docTokens { tf[t, default: 0] += 1 }

            var bm25 = 0.0
            for term in querySet {
                let termFreq = Double(tf[term] ?? 0)
                guard termFreq > 0 else { continue }
                let n = Double(df[term] ?? 0)
                let idf = log(1.0 + (docCount - n + 0.5) / (n + 0.5))
                let denom = termFreq + k1 * (1.0 - b + b * (docLen / avgDocLen))
                bm25 += idf * ((termFreq * (k1 + 1.0)) / denom)
            }

            // Phrase & bigram boost.
            let docLower = documents[idx].lowercased()
            let exactBoost = docLower.contains(queryLower) ? 1.5 : 0.0
            var bigramHits = 0
            if !queryBigrams.isEmpty && docTokens.count >= 2 {
                var docBigrams = Set<String>()
                for i in 0..<(docTokens.count - 1) {
                    docBigrams.insert("\(docTokens[i]) \(docTokens[i + 1])")
                }
                bigramHits = queryBigrams.intersection(docBigrams).count
            }
            let bigramBoost = queryBigrams.isEmpty ? 0.0 : (Double(bigramHits) / Double(queryBigrams.count)) * 0.75

            // Also incorporate hashed cosine similarity for semantic robustness.
            let qVec = VectorMath.localHashedEmbedding(for: query)
            let dVec = VectorMath.localHashedEmbedding(for: documents[idx])
            let hashedCos = max(0.0, Double(VectorMath.dotProduct(qVec, dVec)))

            return bm25 + exactBoost + bigramBoost + hashedCos * 0.5
        }

        let maxRaw = rawScores.max() ?? 0.0
        guard maxRaw > 1e-9 else {
            return Array(repeating: 0.01, count: documents.count)
        }
        return rawScores.map { score in
            let normalized = score / maxRaw
            return max(0.01, min(0.9999, normalized * 0.98 + 0.01))
        }
    }

    private func encodeJSON<T: Encodable>(status: HTTPResponse.Status, payload: T) throws -> Response {
        let data = try JSONEncoder().encode(payload)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }

    private func errorJSON(status: HTTPResponse.Status, message: String) -> Response {
        let safe = SecretRedactor.redact(message)
        let data = (try? JSONEncoder().encode(["error": safe])) ?? Data("{\"error\":\"Request failed\"}".utf8)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }
}
