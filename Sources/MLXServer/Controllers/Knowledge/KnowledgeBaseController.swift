import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore

// MARK: - Request DTOs

public struct KBCreateCollectionRequest: Decodable, Sendable {
    public let name: String
    public let description: String?
    public let embeddingModel: String?

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case embeddingModel = "embedding_model"
    }
}

public struct KBAddDocumentRequest: Decodable, Sendable {
    public let filename: String?
    public let content: String?
    public let contentBase64: String?
    public let path: String?
    public let allowedRoot: String?

    enum CodingKeys: String, CodingKey {
        case filename
        case content
        case contentBase64 = "content_base64"
        case path
        case allowedRoot = "allowed_root"
    }
}

public struct KBQueryRequest: Decodable, Sendable {
    public let query: String
    public let topK: Int?

    enum CodingKeys: String, CodingKey {
        case query
        case topK = "top_k"
    }
}

// MARK: - Controller

public struct KnowledgeBaseController: Sendable {
    private let service: KnowledgeBaseService
    private let storagePoolManager: StoragePoolManager
    private let baseDirectoryURL: URL
    private let isPrivacyModeEnabled: @Sendable () -> Bool

    public init(
        service: KnowledgeBaseService,
        storagePoolManager: StoragePoolManager,
        baseDirectoryURL: URL,
        isPrivacyModeEnabled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.service = service
        self.storagePoolManager = storagePoolManager
        self.baseDirectoryURL = baseDirectoryURL
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func handleListCollections(request: Request, context: MLXRequestContext) async throws -> Response {
        let collections = try await service.listCollections()
        return try encodeJSON(status: .ok, payload: ["collections": collections])
    }

    public func handleCreateCollection(request: Request, context: MLXRequestContext) async throws -> Response {
        let req = try await request.decode(as: KBCreateCollectionRequest.self, context: context)
        do {
            let created = try await service.createCollection(
                name: req.name,
                description: req.description ?? "",
                embeddingModel: req.embeddingModel
            )
            return try encodeJSON(status: .created, payload: created)
        } catch {
            return errorJSON(status: .badRequest, message: error.localizedDescription)
        }
    }

    public func handleDeleteCollection(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let rawId = context.parameters.get("id")?.removingPercentEncoding, !rawId.isEmpty else {
            return errorJSON(status: .badRequest, message: "Collection identifier is required")
        }
        let deleted = try await service.deleteCollection(idOrName: rawId)
        guard deleted else {
            return errorJSON(status: .notFound, message: "Knowledge collection not found")
        }
        struct DeleteCollectionResponse: Encodable {
            let deleted: Bool
            let id: String
        }
        return try encodeJSON(status: .ok, payload: DeleteCollectionResponse(deleted: true, id: rawId))
    }

    public func handleListDocuments(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let rawId = context.parameters.get("id")?.removingPercentEncoding, !rawId.isEmpty else {
            return errorJSON(status: .badRequest, message: "Collection identifier is required")
        }
        guard let collection = try await service.getCollection(idOrName: rawId) else {
            return errorJSON(status: .notFound, message: "Knowledge collection not found")
        }
        let docs = try await service.listDocuments(collectionId: collection.id)
        return try encodeJSON(status: .ok, payload: ["documents": docs])
    }

    public func handleAddDocument(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let rawId = context.parameters.get("id")?.removingPercentEncoding, !rawId.isEmpty else {
            return errorJSON(status: .badRequest, message: "Collection identifier is required")
        }
        guard let collection = try await service.getCollection(idOrName: rawId) else {
            return errorJSON(status: .notFound, message: "Knowledge collection not found")
        }

        let req = try await request.decode(as: KBAddDocumentRequest.self, context: context)

        do {
            // Mode 1: Direct text content payload
            if let content = req.content {
                let filename = (req.filename ?? "document.txt").trimmingCharacters(in: .whitespacesAndNewlines)
                let result = try await service.ingestRawContent(
                    collectionId: collection.id,
                    filename: filename,
                    content: content
                )
                return try encodeJSON(status: .ok, payload: result)
            }

            // Mode 2: Base64 payload (e.g., PDF uploaded by mlxctl kb add)
            if let b64 = req.contentBase64 {
                let filename = (req.filename ?? "document.pdf").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !filename.isEmpty, !filename.contains(".."), !filename.contains("/"), !filename.contains("\0") else {
                    return errorJSON(status: .forbidden, message: "Invalid document filename")
                }
                guard let decoded = Data(base64Encoded: b64) else {
                    return errorJSON(status: .badRequest, message: "Invalid base64 document payload")
                }
                let kind = DocumentTextExtractor.detectKind(filename: filename)
                let text = kind == .pdf
                    ? try DocumentTextExtractor.extractPDF(data: decoded)
                    : try DocumentTextExtractor.decodeText(data: decoded)
                let result = try await service.ingestRawContent(
                    collectionId: collection.id,
                    filename: filename,
                    content: text,
                    kind: kind
                )
                return try encodeJSON(status: .ok, payload: result)
            }

            // Mode 3: Server-side path restricted to registered storage pools or daemon base directory
            if let rawPath = req.path?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
                guard !rawPath.contains("\0") else {
                    return errorJSON(status: .forbidden, message: "Invalid document path")
                }
                let allowedRoots = await permittedRootURLs()
                let fileURL = URL(fileURLWithPath: rawPath).standardizedFileURL

                var validatedRoot: URL? = nil
                if let explicitRoot = req.allowedRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitRoot.isEmpty {
                    let explicitURL = URL(fileURLWithPath: explicitRoot).standardizedFileURL.resolvingSymlinksInPath()
                    let isPermitted = allowedRoots.contains { root in
                        let rootPath = root.resolvingSymlinksInPath().path
                        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                        return explicitURL.path == rootPath || explicitURL.path.hasPrefix(prefix)
                    }
                    guard isPermitted else {
                        return errorJSON(status: .forbidden, message: "Allowed root is outside registered storage pools")
                    }
                    validatedRoot = explicitURL
                } else {
                    validatedRoot = allowedRoots.first { root in
                        let rootPath = root.standardizedFileURL.path
                        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                        return fileURL.path.hasPrefix(prefix)
                    }
                }

                guard let rootURL = validatedRoot else {
                    return errorJSON(status: .forbidden, message: "Document path must reside inside a registered storage pool")
                }

                let result = try await service.ingestFile(
                    collectionId: collection.id,
                    fileURL: fileURL,
                    allowedRootURL: rootURL
                )
                return try encodeJSON(status: .ok, payload: result)
            }

            return errorJSON(status: .badRequest, message: "Provide 'content', 'content_base64', or a validated 'path'")
        } catch let error as MLXStationError {
            if case .permissionDenied(let msg) = error {
                return errorJSON(status: .forbidden, message: msg)
            }
            return errorJSON(status: .badRequest, message: error.localizedDescription)
        } catch {
            return errorJSON(status: .internalServerError, message: error.localizedDescription)
        }
    }

    public func handleQuery(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let rawId = context.parameters.get("id")?.removingPercentEncoding, !rawId.isEmpty else {
            return errorJSON(status: .badRequest, message: "Collection identifier is required")
        }
        let req = try await request.decode(as: KBQueryRequest.self, context: context)
        let queryText = req.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !queryText.isEmpty else {
            return errorJSON(status: .badRequest, message: "Query text must not be empty")
        }
        let topK = min(50, max(1, req.topK ?? 5))
        do {
            let hits = try await service.query(collectionId: rawId, query: queryText, topK: topK)
            return try encodeJSON(status: .ok, payload: ["results": hits])
        } catch let error as MLXStationError {
            if case .modelNotFound(let id) = error {
                return errorJSON(status: .notFound, message: "Knowledge collection not found: \(id)")
            }
            return errorJSON(status: .badRequest, message: error.localizedDescription)
        } catch {
            return errorJSON(status: .internalServerError, message: error.localizedDescription)
        }
    }

    private func permittedRootURLs() async -> [URL] {
        var roots: [URL] = [baseDirectoryURL.standardizedFileURL]
        if let volumes = try? await storagePoolManager.listVolumes() {
            roots.append(contentsOf: volumes.map { $0.path.standardizedFileURL })
        }
        return roots
    }

    private func encodeJSON<T: Encodable>(status: HTTPResponse.Status, payload: T) throws -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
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
