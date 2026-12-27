import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public enum EmbeddingInputValue: Codable, Sendable, Equatable {
    case single(String)
    case batch([String])

    public var texts: [String] {
        switch self {
        case .single(let str):
            return str.isEmpty ? [] : [str]
        case .batch(let arr):
            return arr
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .single(str)
            return
        }
        if let arr = try? container.decode([String].self) {
            self = .batch(arr)
            return
        }
        throw DecodingError.typeMismatch(
            EmbeddingInputValue.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected String or [String] for embedding input")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .single(let str):
            try container.encode(str)
        case .batch(let arr):
            try container.encode(arr)
        }
    }
}

public struct OpenAIEmbeddingRequest: Codable, Sendable {
    public let model: String
    public let input: EmbeddingInputValue
    public let encodingFormat: String?
    public let dimensions: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case input
        case encodingFormat = "encoding_format"
        case dimensions
    }
}

public enum OpenAIEmbeddingPayload: Codable, Sendable, Equatable {
    case floats([Float])
    case base64(String)

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .floats(let values):
            try container.encode(values)
        case .base64(let encoded):
            try container.encode(encoded)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self) {
            self = .base64(str)
            return
        }
        self = .floats(try container.decode([Float].self))
    }
}

public struct OpenAIEmbeddingObject: Codable, Sendable {
    public let object: String
    public let embedding: OpenAIEmbeddingPayload
    public let index: Int

    public init(object: String = "embedding", embedding: OpenAIEmbeddingPayload, index: Int) {
        self.object = object
        self.embedding = embedding
        self.index = index
    }
}

public struct OpenAIEmbeddingUsage: Codable, Sendable {
    public let promptTokens: Int
    public let totalTokens: Int

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case totalTokens = "total_tokens"
    }
}

public struct OpenAIEmbeddingResponse: Codable, Sendable {
    public let object: String
    public let data: [OpenAIEmbeddingObject]
    public let model: String
    public let usage: OpenAIEmbeddingUsage

    public init(object: String = "list", data: [OpenAIEmbeddingObject], model: String, usage: OpenAIEmbeddingUsage) {
        self.object = object
        self.data = data
        self.model = model
        self.usage = usage
    }
}

public struct OllamaEmbedRequest: Codable, Sendable {
    public let model: String
    public let input: EmbeddingInputValue
}

public struct OllamaEmbedResponse: Codable, Sendable {
    public let model: String
    public let embeddings: [[Float]]
}

public struct OllamaLegacyEmbeddingRequest: Codable, Sendable {
    public let model: String
    public let prompt: String
}

public struct OllamaLegacyEmbeddingResponse: Codable, Sendable {
    public let embedding: [Float]
}

public struct EmbeddingsController: Sendable {
    private let modelResolver: ModelResolver
    private let storagePoolManager: StoragePoolManager
    private let embeddingEngine: any EmbeddingEngine

    public init(
        modelResolver: ModelResolver,
        storagePoolManager: StoragePoolManager,
        embeddingEngine: any EmbeddingEngine = MLXSwiftEmbeddingEngine()
    ) {
        self.modelResolver = modelResolver
        self.storagePoolManager = storagePoolManager
        self.embeddingEngine = embeddingEngine
    }

    /// Handles `POST /v1/embeddings` (OpenAI format).
    public func handleOpenAIEmbeddings(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let req = try JSONDecoder().decode(OpenAIEmbeddingRequest.self, from: buffer)
        let texts = req.input.texts
        try validateInputs(texts)

        let resolved = try await modelResolver.resolve(modelName: req.model)
        let modelURL = try await resolveModelDirectory(modelId: resolved.targetModelId)
        let result = try await embeddingEngine.embed(texts: texts, modelURL: modelURL, modelId: resolved.targetModelId)

        let useBase64 = req.encodingFormat?.lowercased() == "base64"
        let items: [OpenAIEmbeddingObject] = result.embeddings.enumerated().map { index, rawVector in
            let adjusted = adjustDimensions(rawVector, targetDimensions: req.dimensions)
            let payload: OpenAIEmbeddingPayload = useBase64
                ? .base64(Self.encodeFloat32Base64(adjusted))
                : .floats(adjusted)
            return OpenAIEmbeddingObject(embedding: payload, index: index)
        }

        let responseDTO = OpenAIEmbeddingResponse(
            data: items,
            model: resolved.targetModelId,
            usage: OpenAIEmbeddingUsage(promptTokens: result.promptTokens, totalTokens: result.promptTokens)
        )
        return try encodeJSONResponse(responseDTO)
    }

    /// Handles `POST /api/embed` (Ollama modern format).
    public func handleOllamaEmbed(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let req = try JSONDecoder().decode(OllamaEmbedRequest.self, from: buffer)
        let texts = req.input.texts
        try validateInputs(texts)

        let cleanModel = req.model.replacingOccurrences(of: ":latest", with: "")
        let resolved = try await modelResolver.resolve(modelName: cleanModel)
        let modelURL = try await resolveModelDirectory(modelId: resolved.targetModelId)
        let result = try await embeddingEngine.embed(texts: texts, modelURL: modelURL, modelId: resolved.targetModelId)

        let responseDTO = OllamaEmbedResponse(model: resolved.targetModelId, embeddings: result.embeddings)
        return try encodeJSONResponse(responseDTO)
    }

    /// Handles `POST /api/embeddings` (Ollama legacy format).
    public func handleOllamaLegacyEmbeddings(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let req = try JSONDecoder().decode(OllamaLegacyEmbeddingRequest.self, from: buffer)
        let texts = req.prompt.isEmpty ? [] : [req.prompt]
        try validateInputs(texts)

        let cleanModel = req.model.replacingOccurrences(of: ":latest", with: "")
        let resolved = try await modelResolver.resolve(modelName: cleanModel)
        let modelURL = try await resolveModelDirectory(modelId: resolved.targetModelId)
        let result = try await embeddingEngine.embed(texts: texts, modelURL: modelURL, modelId: resolved.targetModelId)

        let responseDTO = OllamaLegacyEmbeddingResponse(embedding: result.embeddings.first ?? [])
        return try encodeJSONResponse(responseDTO)
    }

    private func validateInputs(_ texts: [String]) throws {
        guard !texts.isEmpty else {
            throw HTTPError(.badRequest, message: "Embedding input must not be empty.")
        }
        guard texts.count <= MLXSwiftEmbeddingEngine.maxBatchSize else {
            throw HTTPError(.badRequest, message: "Embedding batch size exceeds maximum of \(MLXSwiftEmbeddingEngine.maxBatchSize).")
        }
    }

    private func resolveModelDirectory(modelId: String) async throws -> URL {
        do {
            return try await storagePoolManager.resolveModelPath(modelId: modelId)
        } catch {
            throw HTTPError(.notFound, message: "Embedding model '\(modelId)' not found or volume unavailable.")
        }
    }

    private func adjustDimensions(_ vector: [Float], targetDimensions: Int?) -> [Float] {
        guard let targetDimensions, targetDimensions > 0, targetDimensions < vector.count else {
            return vector
        }
        let sliced = Array(vector.prefix(targetDimensions))
        let sumSq = sliced.reduce(Float(0)) { $0 + ($1 * $1) }
        let norm = sqrt(sumSq)
        guard norm > 1e-12 else { return sliced }
        return sliced.map { $0 / norm }
    }

    private static func encodeFloat32Base64(_ vector: [Float]) -> String {
        var bytes = Data(capacity: vector.count * MemoryLayout<Float32>.size)
        for val in vector {
            var le = Float32(val).bitPattern.littleEndian
            withUnsafeBytes(of: &le) { ptr in
                bytes.append(contentsOf: ptr)
            }
        }
        return bytes.base64EncodedString()
    }

    private func encodeJSONResponse<T: Encodable>(_ value: T) throws -> Response {
        let data = try JSONEncoder().encode(value)
        var buf = ByteBufferAllocator().buffer(capacity: data.count)
        buf.writeBytes(data)
        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buf))
    }
}
