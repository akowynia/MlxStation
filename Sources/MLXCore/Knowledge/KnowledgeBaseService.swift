import Foundation
import GRDB
import Accelerate
import PDFKit
import CryptoKit

// MARK: - Public DTOs

public struct KnowledgeCollectionSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    public let embeddingModel: String?
    public let documentCount: Int
    public let chunkCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        name: String,
        description: String,
        embeddingModel: String?,
        documentCount: Int,
        chunkCount: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.embeddingModel = embeddingModel
        self.documentCount = documentCount
        self.chunkCount = chunkCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct KnowledgeDocumentSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let collectionId: String
    public let filename: String
    public let sourcePath: String
    public let contentSHA256: String
    public let fileSizeBytes: Int64
    public let chunkCount: Int
    public let indexedAt: Date

    public init(
        id: String,
        collectionId: String,
        filename: String,
        sourcePath: String,
        contentSHA256: String,
        fileSizeBytes: Int64,
        chunkCount: Int,
        indexedAt: Date
    ) {
        self.id = id
        self.collectionId = collectionId
        self.filename = filename
        self.sourcePath = sourcePath
        self.contentSHA256 = contentSHA256
        self.fileSizeBytes = fileSizeBytes
        self.chunkCount = chunkCount
        self.indexedAt = indexedAt
    }
}

public enum KnowledgeIngestStatus: String, Codable, Sendable, Equatable {
    case inserted
    case updated
    case unchanged
}

public struct KnowledgeIngestResult: Codable, Sendable, Equatable {
    public let documentId: String
    public let collectionId: String
    public let filename: String
    public let status: KnowledgeIngestStatus
    public let chunkCount: Int
    public let contentSHA256: String

    public init(
        documentId: String,
        collectionId: String,
        filename: String,
        status: KnowledgeIngestStatus,
        chunkCount: Int,
        contentSHA256: String
    ) {
        self.documentId = documentId
        self.collectionId = collectionId
        self.filename = filename
        self.status = status
        self.chunkCount = chunkCount
        self.contentSHA256 = contentSHA256
    }
}

public struct KnowledgeSearchHit: Identifiable, Codable, Sendable, Equatable {
    public var id: String { chunkId }
    public let chunkId: String
    public let documentId: String
    public let filename: String
    public let heading: String?
    public let content: String
    public let snippet: String
    public let rrfScore: Double
    public let ftsRank: Int?
    public let vectorScore: Float?
    public let vectorRank: Int?

    public init(
        chunkId: String,
        documentId: String,
        filename: String,
        heading: String?,
        content: String,
        snippet: String,
        rrfScore: Double,
        ftsRank: Int?,
        vectorScore: Float?,
        vectorRank: Int?
    ) {
        self.chunkId = chunkId
        self.documentId = documentId
        self.filename = filename
        self.heading = heading
        self.content = content
        self.snippet = snippet
        self.rrfScore = rrfScore
        self.ftsRank = ftsRank
        self.vectorScore = vectorScore
        self.vectorRank = vectorRank
    }
}

// MARK: - Text Extraction

public enum DocumentSourceKind: Sendable, Equatable {
    case markdown
    case code
    case pdf
    case plainText
}

public struct ExtractedDocument: Sendable {
    public let text: String
    public let kind: DocumentSourceKind
    public let fileSizeBytes: Int64
}

public enum DocumentTextExtractor {
    public static let maxFileSizeBytes: Int64 = 50 * 1024 * 1024 // 50 MB safety cap

    private static let markdownExtensions: Set<String> = ["md", "markdown"]
    private static let codeExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go",
        "c", "cpp", "cc", "h", "hpp", "java", "kt", "rb", "sh", "sql"
    ]
    private static let textExtensions: Set<String> = [
        "txt", "json", "yaml", "yml", "toml", "csv", "tsv", "xml", "html", "htm", "log", "cfg", "ini"
    ]

    public static func detectKind(filename: String) -> DocumentSourceKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if markdownExtensions.contains(ext) { return .markdown }
        if codeExtensions.contains(ext) { return .code }
        return .plainText
    }

    public static func isSupportedExtension(filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return ext == "pdf" || markdownExtensions.contains(ext) || codeExtensions.contains(ext) || textExtensions.contains(ext)
    }

    public static func extract(from url: URL) throws -> ExtractedDocument {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? Int64) ?? 0
        guard size >= 0, size <= maxFileSizeBytes else {
            throw MLXStationError.invalidState("Document exceeds the 50 MB indexing limit")
        }
        let kind = detectKind(filename: url.lastPathComponent)
        if kind == .pdf {
            let text = try extractPDF(from: url)
            return ExtractedDocument(text: text, kind: .pdf, fileSizeBytes: size)
        }
        let data = try Data(contentsOf: url)
        let text = try decodeText(data: data)
        return ExtractedDocument(text: text, kind: kind, fileSizeBytes: Int64(data.count))
    }

    public static func extractPDF(from url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw MLXStationError.invalidState("Unable to parse PDF document")
        }
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pageText.isEmpty {
                pages.append(pageText)
            }
        }
        return pages.joined(separator: "\n\n")
    }

    public static func extractPDF(data: Data) throws -> String {
        guard Int64(data.count) <= maxFileSizeBytes else {
            throw MLXStationError.invalidState("PDF payload exceeds the 50 MB indexing limit")
        }
        guard let document = PDFDocument(data: data) else {
            throw MLXStationError.invalidState("Unable to parse PDF document data")
        }
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pageText.isEmpty {
                pages.append(pageText)
            }
        }
        return pages.joined(separator: "\n\n")
    }

    public static func decodeText(data: Data) throws -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            if utf8.utf8.contains(0) {
                throw MLXStationError.invalidState("Binary files cannot be indexed as text")
            }
            return utf8
        }
        if data.contains(0) {
            throw MLXStationError.invalidState("Binary files cannot be indexed as text")
        }
        guard let latin = String(data: data, encoding: .isoLatin1) else {
            throw MLXStationError.invalidState("Unable to decode text document")
        }
        return latin
    }
}

// MARK: - Chunking

public struct DocumentChunk: Sendable, Equatable {
    public let index: Int
    public let heading: String?
    public let content: String
    public let tokenEstimate: Int
}

public enum DocumentChunker {
    public static let defaultTargetTokens = 512
    public static let defaultOverlapTokens = 64
    private static let charsPerToken = 4

    private static let codeBoundaryPrefixes: [String] = [
        "func ", "public func ", "private func ", "internal func ", "static func ", "override func ",
        "def ", "async def ",
        "class ", "public class ", "final class ", "struct ", "public struct ",
        "actor ", "public actor ", "enum ", "public enum ", "extension ", "public extension ",
        "function ", "export function ", "export class ", "export default ", "impl ", "fn ", "pub fn "
    ]

    public static func chunk(
        text: String,
        kind: DocumentSourceKind,
        targetTokens: Int = defaultTargetTokens,
        overlapTokens: Int = defaultOverlapTokens
    ) -> [DocumentChunk] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        let targetChars = max(128, targetTokens * charsPerToken)
        let overlapChars = max(0, min(targetChars / 2, overlapTokens * charsPerToken))

        let lines = normalized.components(separatedBy: "\n")
        var sections: [(heading: String?, lines: [String])] = []
        var currentHeading: String? = nil
        var currentLines: [String] = []

        func flushSection() {
            let trimmedLines = currentLines
            if !trimmedLines.isEmpty && trimmedLines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                sections.append((heading: currentHeading, lines: trimmedLines))
            }
            currentLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if kind == .markdown, let heading = parseMarkdownHeading(line) {
                flushSection()
                currentHeading = heading
                currentLines.append(line)
            } else if kind == .code, isCodeBoundary(line), !currentLines.isEmpty {
                let currentSize = currentLines.reduce(0) { $0 + $1.count + 1 }
                if currentSize >= targetChars / 3 {
                    flushSection()
                }
                currentLines.append(line)
            } else {
                currentLines.append(line)
            }
        }
        flushSection()

        var results: [DocumentChunk] = []
        var chunkIndex = 0

        for section in sections {
            let sectionText = section.lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sectionText.isEmpty else { continue }

            if sectionText.count <= targetChars {
                results.append(DocumentChunk(
                    index: chunkIndex,
                    heading: section.heading,
                    content: sectionText,
                    tokenEstimate: estimateTokens(sectionText)
                ))
                chunkIndex += 1
                continue
            }

            let subChunks = splitWithOverlap(text: sectionText, targetChars: targetChars, overlapChars: overlapChars)
            for piece in subChunks {
                results.append(DocumentChunk(
                    index: chunkIndex,
                    heading: section.heading,
                    content: piece,
                    tokenEstimate: estimateTokens(piece)
                ))
                chunkIndex += 1
            }
        }

        return results
    }

    private static func parseMarkdownHeading(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for level in ["#### ", "### ", "## ", "# "] {
            if trimmed.hasPrefix(level) {
                let title = String(trimmed.dropFirst(level.count)).trimmingCharacters(in: .whitespaces)
                return title.isEmpty ? nil : title
            }
        }
        return nil
    }

    private static func isCodeBoundary(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return codeBoundaryPrefixes.contains { trimmed.hasPrefix($0) }
    }

    private static func splitWithOverlap(text: String, targetChars: Int, overlapChars: Int) -> [String] {
        var chunks: [String] = []
        let chars = Array(text)
        let total = chars.count
        var start = 0

        while start < total {
            var end = min(total, start + targetChars)
            if end < total {
                // Prefer breaking at newline or whitespace inside the trailing 25% of the window.
                let minBreak = start + (targetChars * 3) / 4
                var chosenBreak: Int? = nil
                for idx in stride(from: end - 1, through: minBreak, by: -1) {
                    if chars[idx] == "\n" {
                        chosenBreak = idx
                        break
                    }
                }
                if chosenBreak == nil {
                    for idx in stride(from: end - 1, through: minBreak, by: -1) {
                        if chars[idx].isWhitespace {
                            chosenBreak = idx
                            break
                        }
                    }
                }
                if let chosen = chosenBreak, chosen > start {
                    end = chosen
                }
            }

            let slice = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                chunks.append(slice)
            }
            if end >= total { break }
            let nextStart = max(start + 1, end - overlapChars)
            start = nextStart
        }

        return chunks
    }

    public static func estimateTokens(_ text: String) -> Int {
        max(1, (text.count + charsPerToken - 1) / charsPerToken)
    }
}

// MARK: - Vector Helpers (Accelerate)

public enum VectorMath {
    public static let fallbackDimension = 256

    public static func normalizeL2(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSquares: Float = 0
        vDSP_dotpr(vector, 1, vector, 1, &sumSquares, vDSP_Length(vector.count))
        let norm = sqrt(sumSquares)
        guard norm > 1e-8 else { return vector }
        var divisor = norm
        var normalized = [Float](repeating: 0, count: vector.count)
        vDSP_vsdiv(vector, 1, &divisor, &normalized, 1, vDSP_Length(vector.count))
        return normalized
    }

    public static func dotProduct(_ a: [Float], _ b: [Float]) -> Float {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(count))
        return result
    }

    public static func dotProduct(_ query: [Float], blobData: Data) -> Float {
        let floatSize = MemoryLayout<Float>.stride
        guard blobData.count >= floatSize else { return 0 }
        let dim = blobData.count / floatSize
        guard dim == query.count, dim > 0 else { return 0 }
        var result: Float = 0
        blobData.withUnsafeBytes { rawBuffer in
            let floats = rawBuffer.bindMemory(to: Float.self)
            guard let basePtr = floats.baseAddress else { return }
            vDSP_dotpr(query, 1, basePtr, 1, &result, vDSP_Length(dim))
        }
        return result
    }

    public static func encodeFloat32(_ vector: [Float]) -> Data {
        vector.withUnsafeBytes { Data($0) }
    }

    public static func decodeFloat32(_ data: Data) -> [Float] {
        let floatSize = MemoryLayout<Float>.stride
        guard data.count >= floatSize else { return [] }
        let count = data.count / floatSize
        return data.withUnsafeBytes { rawBuffer in
            let floats = rawBuffer.bindMemory(to: Float.self)
            return Array(floats.prefix(count))
        }
    }

    /// Deterministic L2-normalized local feature-hashing vector fallback
    /// used when no neural embedding model is loaded.
    public static func localHashedEmbedding(for text: String, dimension: Int = fallbackDimension) -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return vector }

        for token in tokens {
            addHashedFeature(token, weight: 1.0, to: &vector, dimension: dimension)
            if token.count >= 4 {
                let chars = Array(token)
                for i in 0...(chars.count - 3) {
                    let trigram = String(chars[i..<(i + 3)])
                    addHashedFeature("tg:\(trigram)", weight: 0.35, to: &vector, dimension: dimension)
                }
            }
        }
        if tokens.count >= 2 {
            for i in 0..<(tokens.count - 1) {
                addHashedFeature("bg:\(tokens[i])_\(tokens[i + 1])", weight: 0.5, to: &vector, dimension: dimension)
            }
        }

        return normalizeL2(vector)
    }

    public static func tokenize(_ text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []
        var current = ""
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func addHashedFeature(_ feature: String, weight: Float, to vector: inout [Float], dimension: Int) {
        let digest = SHA256.hash(data: Data(feature.utf8))
        var iterator = digest.makeIterator()
        let b0 = UInt64(iterator.next() ?? 0)
        let b1 = UInt64(iterator.next() ?? 0)
        let b2 = UInt64(iterator.next() ?? 0)
        let hash = (b0 << 16) | (b1 << 8) | b2
        let bucket = Int(hash % UInt64(dimension))
        let sign: Float = (b2 & 1) == 0 ? 1.0 : -1.0
        vector[bucket] += sign * weight
    }
}

// MARK: - KnowledgeBaseService Actor

public actor KnowledgeBaseService {
    public static let databaseFileName = "knowledge.sqlite"
    public static let defaultBatchSize = 64
    public static let rrfConstant = 60

    private let dbWriter: any DatabaseWriter
    private let storagePoolManager: StoragePoolManager?
    private var embeddingProvider: (@Sendable ([String]) async throws -> [[Float]])?

    public init(
        databaseURL: URL? = nil,
        inMemory: Bool = false,
        storagePoolManager: StoragePoolManager? = nil,
        embeddingProvider: (@Sendable ([String]) async throws -> [[Float]])? = nil
    ) throws {
        self.storagePoolManager = storagePoolManager
        self.embeddingProvider = embeddingProvider

        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }

        if inMemory {
            self.dbWriter = try DatabaseQueue(configuration: config)
        } else {
            let resolvedURL = databaseURL ?? DatabaseManager.defaultDirectoryURL.appendingPathComponent(Self.databaseFileName)
            let parentDir = resolvedURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parentDir.path) {
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            if resolvedURL.path.contains("\0") {
                throw MLXStationError.permissionDenied("Invalid database path")
            }
            let dbPool = try DatabasePool(path: resolvedURL.path, configuration: config)
            self.dbWriter = dbPool
        }

        try Self.runMigrations(on: self.dbWriter)
    }

    public func setEmbeddingProvider(_ provider: (@Sendable ([String]) async throws -> [[Float]])?) {
        self.embeddingProvider = provider
    }

    // MARK: - Security Validation

    /// Validates that `fileURL` stays strictly inside `allowedRootURL` and contains
    /// no traversal components or symlinks escaping the boundary.
    public static func validateDocumentFileURL(_ fileURL: URL, within allowedRootURL: URL) throws -> URL {
        let rawPath = fileURL.path
        guard !rawPath.isEmpty, !rawPath.contains("\0") else {
            throw MLXStationError.permissionDenied("Invalid document path")
        }

        let rootStandardized = allowedRootURL.standardizedFileURL
        let rootResolved = rootStandardized.resolvingSymlinksInPath()
        let rootPrefix = rootStandardized.path.hasSuffix("/") ? rootStandardized.path : rootStandardized.path + "/"
        let resolvedPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"

        let candidateStandardized = fileURL.standardizedFileURL
        guard candidateStandardized.path.hasPrefix(rootPrefix) || candidateStandardized.path.hasPrefix(resolvedPrefix) else {
            throw MLXStationError.permissionDenied("Document path escapes allowed directory")
        }

        let relativePath: String
        if candidateStandardized.path.hasPrefix(rootPrefix) {
            relativePath = String(candidateStandardized.path.dropFirst(rootPrefix.count))
        } else {
            relativePath = String(candidateStandardized.path.dropFirst(resolvedPrefix.count))
        }

        _ = try StoragePoolManager.validateSafeRelativePath(relativePath, within: rootStandardized)

        // Check every intermediate component and the leaf via lstat for symlinks escaping the root.
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var currentURL = rootResolved
        for component in components {
            currentURL.appendPathComponent(component)
            var statBuf = stat()
            if lstat(currentURL.path, &statBuf) == 0 {
                if (statBuf.st_mode & S_IFMT) == S_IFLNK {
                    let targetResolved = currentURL.resolvingSymlinksInPath()
                    guard targetResolved.path.hasPrefix(resolvedPrefix) else {
                        throw MLXStationError.permissionDenied("Symlink target escapes allowed directory")
                    }
                }
            }
        }

        let finalResolved = candidateStandardized.resolvingSymlinksInPath()
        guard finalResolved.path.hasPrefix(resolvedPrefix) else {
            throw MLXStationError.permissionDenied("Resolved document path escapes allowed directory")
        }

        return finalResolved
    }

    // MARK: - Collections CRUD

    @discardableResult
    public func createCollection(
        name: String,
        description: String = "",
        embeddingModel: String? = nil
    ) async throws -> KnowledgeCollectionSummary {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 128, !trimmedName.contains("\0") else {
            throw MLXStationError.invalidState("Collection name must be non-empty and at most 128 characters")
        }
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let id = UUID().uuidString

        return try await dbWriter.write { db in
            if let existing = try Row.fetchOne(
                db,
                sql: "SELECT id FROM kb_collections WHERE name = ?",
                arguments: [trimmedName]
            ) {
                let existingId: String = existing["id"]
                throw MLXStationError.invalidState("Collection '\(trimmedName)' already exists (id: \(existingId))")
            }

            try db.execute(
                sql: """
                    INSERT INTO kb_collections (id, name, description, embedding_model, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [id, trimmedName, trimmedDesc, embeddingModel, now.timeIntervalSince1970, now.timeIntervalSince1970]
            )

            return KnowledgeCollectionSummary(
                id: id,
                name: trimmedName,
                description: trimmedDesc,
                embeddingModel: embeddingModel,
                documentCount: 0,
                chunkCount: 0,
                createdAt: now,
                updatedAt: now
            )
        }
    }

    public func listCollections() async throws -> [KnowledgeCollectionSummary] {
        try await dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.id, c.name, c.description, c.embedding_model, c.created_at, c.updated_at,
                       (SELECT COUNT(*) FROM kb_documents d WHERE d.collection_id = c.id) AS doc_count,
                       (SELECT COUNT(*) FROM kb_chunks ch WHERE ch.collection_id = c.id) AS chunk_count
                FROM kb_collections c
                ORDER BY c.updated_at DESC, c.name ASC
                """)
            return rows.map { row in
                KnowledgeCollectionSummary(
                    id: row["id"],
                    name: row["name"],
                    description: row["description"],
                    embeddingModel: row["embedding_model"],
                    documentCount: Int(row["doc_count"] as Int64),
                    chunkCount: Int(row["chunk_count"] as Int64),
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"])
                )
            }
        }
    }

    public func getCollection(idOrName: String) async throws -> KnowledgeCollectionSummary? {
        let trimmed = idOrName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try await dbWriter.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT c.id, c.name, c.description, c.embedding_model, c.created_at, c.updated_at,
                       (SELECT COUNT(*) FROM kb_documents d WHERE d.collection_id = c.id) AS doc_count,
                       (SELECT COUNT(*) FROM kb_chunks ch WHERE ch.collection_id = c.id) AS chunk_count
                FROM kb_collections c
                WHERE c.id = ? OR c.name = ?
                LIMIT 1
                """, arguments: [trimmed, trimmed]) else {
                return nil
            }
            return KnowledgeCollectionSummary(
                id: row["id"],
                name: row["name"],
                description: row["description"],
                embeddingModel: row["embedding_model"],
                documentCount: Int(row["doc_count"] as Int64),
                chunkCount: Int(row["chunk_count"] as Int64),
                createdAt: Date(timeIntervalSince1970: row["created_at"]),
                updatedAt: Date(timeIntervalSince1970: row["updated_at"])
            )
        }
    }

    @discardableResult
    public func deleteCollection(idOrName: String) async throws -> Bool {
        guard let collection = try await getCollection(idOrName: idOrName) else {
            return false
        }
        return try await dbWriter.write { db in
            try db.execute(sql: "DELETE FROM kb_chunks_fts WHERE collection_id = ?", arguments: [collection.id])
            try db.execute(sql: "DELETE FROM kb_collections WHERE id = ?", arguments: [collection.id])
            return db.changesCount > 0
        }
    }

    public func listDocuments(collectionId: String) async throws -> [KnowledgeDocumentSummary] {
        try await dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, collection_id, filename, source_path, content_sha256, file_size_bytes, chunk_count, indexed_at
                FROM kb_documents
                WHERE collection_id = ?
                ORDER BY indexed_at DESC, filename ASC
                """, arguments: [collectionId])
            return rows.map { row in
                KnowledgeDocumentSummary(
                    id: row["id"],
                    collectionId: row["collection_id"],
                    filename: row["filename"],
                    sourcePath: row["source_path"],
                    contentSHA256: row["content_sha256"],
                    fileSizeBytes: row["file_size_bytes"],
                    chunkCount: Int(row["chunk_count"] as Int64),
                    indexedAt: Date(timeIntervalSince1970: row["indexed_at"])
                )
            }
        }
    }

    @discardableResult
    public func removeDocument(documentId: String) async throws -> Bool {
        try await dbWriter.write { db in
            let chunkIds = try String.fetchAll(db, sql: "SELECT id FROM kb_chunks WHERE document_id = ?", arguments: [documentId])
            for cid in chunkIds {
                try db.execute(sql: "DELETE FROM kb_chunks_fts WHERE chunk_id = ?", arguments: [cid])
            }
            try db.execute(sql: "DELETE FROM kb_documents WHERE id = ?", arguments: [documentId])
            return db.changesCount > 0
        }
    }

    // MARK: - Document Ingestion

    @discardableResult
    public func ingestFile(
        collectionId: String,
        fileURL: URL,
        allowedRootURL: URL
    ) async throws -> KnowledgeIngestResult {
        let safeURL = try Self.validateDocumentFileURL(fileURL, within: allowedRootURL)
        let extracted = try DocumentTextExtractor.extract(from: safeURL)
        let digest = Self.sha256Hex(Data(extracted.text.utf8))

        let rootResolved = allowedRootURL.resolvingSymlinksInPath().path
        let prefix = rootResolved.hasSuffix("/") ? rootResolved : rootResolved + "/"
        let relativeKey = safeURL.path.hasPrefix(prefix)
            ? String(safeURL.path.dropFirst(prefix.count))
            : safeURL.lastPathComponent

        return try await ingestExtracted(
            collectionId: collectionId,
            filename: safeURL.lastPathComponent,
            sourcePath: relativeKey,
            content: extracted.text,
            kind: extracted.kind,
            fileSizeBytes: extracted.fileSizeBytes,
            contentSHA256: digest
        )
    }

    /// Directly ingests a user-selected file URL (e.g., from a native macOS file picker).
    @discardableResult
    public func ingestUserSelectedFile(
        collectionId: String,
        fileURL: URL
    ) async throws -> KnowledgeIngestResult {
        let parentDir = fileURL.deletingLastPathComponent()
        return try await ingestFile(collectionId: collectionId, fileURL: fileURL, allowedRootURL: parentDir)
    }

    @discardableResult
    public func ingestRawContent(
        collectionId: String,
        filename: String,
        sourcePath: String? = nil,
        content: String,
        kind: DocumentSourceKind? = nil
    ) async throws -> KnowledgeIngestResult {
        let cleanFilename = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanFilename.isEmpty,
              !cleanFilename.contains("\0"),
              !cleanFilename.contains(".."),
              !cleanFilename.contains("/") else {
            throw MLXStationError.permissionDenied("Invalid document filename")
        }
        let rawData = Data(content.utf8)
        guard Int64(rawData.count) <= DocumentTextExtractor.maxFileSizeBytes else {
            throw MLXStationError.invalidState("Document exceeds the 50 MB indexing limit")
        }
        let resolvedKind = kind ?? DocumentTextExtractor.detectKind(filename: cleanFilename)
        let resolvedSource = sourcePath ?? cleanFilename
        let digest = Self.sha256Hex(rawData)

        return try await ingestExtracted(
            collectionId: collectionId,
            filename: cleanFilename,
            sourcePath: resolvedSource,
            content: content,
            kind: resolvedKind,
            fileSizeBytes: Int64(rawData.count),
            contentSHA256: digest
        )
    }

    private func ingestExtracted(
        collectionId: String,
        filename: String,
        sourcePath: String,
        content: String,
        kind: DocumentSourceKind,
        fileSizeBytes: Int64,
        contentSHA256: String
    ) async throws -> KnowledgeIngestResult {
        // Resolve collection ID (accepting either ID or name).
        guard let collection = try await getCollection(idOrName: collectionId) else {
            throw MLXStationError.modelNotFound(id: collectionId)
        }
        let resolvedCollectionId = collection.id

        // Incremental reindex check via SHA-256.
        let existing = try await dbWriter.read { db -> (id: String, sha: String, chunkCount: Int)? in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT id, content_sha256, chunk_count FROM kb_documents WHERE collection_id = ? AND source_path = ?",
                arguments: [resolvedCollectionId, sourcePath]
            ) else {
                return nil
            }
            return (row["id"], row["content_sha256"], Int(row["chunk_count"] as Int64))
        }

        if let existing, existing.sha == contentSHA256 {
            return KnowledgeIngestResult(
                documentId: existing.id,
                collectionId: resolvedCollectionId,
                filename: filename,
                status: .unchanged,
                chunkCount: existing.chunkCount,
                contentSHA256: contentSHA256
            )
        }

        let chunks = DocumentChunker.chunk(text: content, kind: kind)
        let embeddings = try await embedBatched(chunks.map(\.content))

        let documentId = existing?.id ?? UUID().uuidString
        let status: KnowledgeIngestStatus = existing == nil ? .inserted : .updated
        let now = Date().timeIntervalSince1970

        try await dbWriter.write { db in
            if existing != nil {
                let oldChunkIds = try String.fetchAll(db, sql: "SELECT id FROM kb_chunks WHERE document_id = ?", arguments: [documentId])
                for cid in oldChunkIds {
                    try db.execute(sql: "DELETE FROM kb_chunks_fts WHERE chunk_id = ?", arguments: [cid])
                }
                try db.execute(sql: "DELETE FROM kb_chunks WHERE document_id = ?", arguments: [documentId])
                try db.execute(
                    sql: """
                        UPDATE kb_documents
                        SET filename = ?, content_sha256 = ?, file_size_bytes = ?, chunk_count = ?, indexed_at = ?
                        WHERE id = ?
                        """,
                    arguments: [filename, contentSHA256, fileSizeBytes, chunks.count, now, documentId]
                )
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO kb_documents (id, collection_id, filename, source_path, content_sha256, file_size_bytes, chunk_count, indexed_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [documentId, resolvedCollectionId, filename, sourcePath, contentSHA256, fileSizeBytes, chunks.count, now]
                )
            }

            for (idx, chunk) in chunks.enumerated() {
                let chunkId = UUID().uuidString
                let vec = idx < embeddings.count ? embeddings[idx] : VectorMath.localHashedEmbedding(for: chunk.content)
                let blob = VectorMath.encodeFloat32(vec)

                try db.execute(
                    sql: """
                        INSERT INTO kb_chunks (id, collection_id, document_id, chunk_index, heading, content, token_estimate, embedding, embedding_dim)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        chunkId,
                        resolvedCollectionId,
                        documentId,
                        chunk.index,
                        chunk.heading,
                        chunk.content,
                        chunk.tokenEstimate,
                        blob,
                        vec.count
                    ]
                )
                try db.execute(
                    sql: "INSERT INTO kb_chunks_fts (content, chunk_id, collection_id) VALUES (?, ?, ?)",
                    arguments: [chunk.content, chunkId, resolvedCollectionId]
                )
            }

            try db.execute(
                sql: "UPDATE kb_collections SET updated_at = ? WHERE id = ?",
                arguments: [now, resolvedCollectionId]
            )
        }

        return KnowledgeIngestResult(
            documentId: documentId,
            collectionId: resolvedCollectionId,
            filename: filename,
            status: status,
            chunkCount: chunks.count,
            contentSHA256: contentSHA256
        )
    }

    // MARK: - Hybrid Search (FTS5 BM25 + Accelerate vDSP_dotpr + RRF)

    public func query(
        collectionId: String,
        query: String,
        topK: Int = 5
    ) async throws -> [KnowledgeSearchHit] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, topK > 0 else { return [] }

        guard let collection = try await getCollection(idOrName: collectionId) else {
            throw MLXStationError.modelNotFound(id: collectionId)
        }
        let resolvedCollectionId = collection.id
        let candidateLimit = max(topK * 4, 20)

        // 1. FTS5 BM25 search with sanitized query syntax.
        let sanitizedFTS = Self.sanitizeFTSQuery(trimmedQuery)
        let ftsMatches: [(chunkId: String, rank: Int)] = try await dbWriter.read { db in
            guard let ftsQuery = sanitizedFTS else { return [] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT chunk_id, bm25(kb_chunks_fts) AS score
                FROM kb_chunks_fts
                WHERE collection_id = ? AND kb_chunks_fts MATCH ?
                ORDER BY score ASC
                LIMIT ?
                """, arguments: [resolvedCollectionId, ftsQuery, candidateLimit])
            return rows.enumerated().map { (offset, row) in
                (chunkId: row["chunk_id"] as String, rank: offset + 1)
            }
        }

        // 2. Vector similarity search via Accelerate vDSP_dotpr.
        let queryEmbedding = try await embedSingle(trimmedQuery)
        let vectorCandidates = try await dbWriter.read { db -> [(chunkId: String, documentId: String, filename: String, heading: String?, content: String, embedding: Data, dim: Int)] in
            let rows = try Row.fetchAll(db, sql: """
                SELECT ch.id, ch.document_id, d.filename, ch.heading, ch.content, ch.embedding, ch.embedding_dim
                FROM kb_chunks ch
                INNER JOIN kb_documents d ON d.id = ch.document_id
                WHERE ch.collection_id = ?
                """, arguments: [resolvedCollectionId])
            return rows.compactMap { row in
                guard let blob: Data = row["embedding"] else { return nil }
                return (
                    chunkId: row["id"],
                    documentId: row["document_id"],
                    filename: row["filename"],
                    heading: row["heading"],
                    content: row["content"],
                    embedding: blob,
                    dim: Int(row["embedding_dim"] as Int64)
                )
            }
        }

        var metadataById: [String: (documentId: String, filename: String, heading: String?, content: String)] = [:]
        var scoredVectors: [(chunkId: String, score: Float)] = []
        scoredVectors.reserveCapacity(vectorCandidates.count)

        let queryHashedFallback: [Float]? = vectorCandidates.contains(where: { $0.dim == VectorMath.fallbackDimension })
            ? VectorMath.localHashedEmbedding(for: trimmedQuery)
            : nil

        for item in vectorCandidates {
            metadataById[item.chunkId] = (item.documentId, item.filename, item.heading, item.content)
            let activeQueryVec: [Float]?
            if item.dim == queryEmbedding.count {
                activeQueryVec = queryEmbedding
            } else if item.dim == VectorMath.fallbackDimension, let fallback = queryHashedFallback {
                activeQueryVec = fallback
            } else {
                activeQueryVec = nil
            }
            if let qv = activeQueryVec {
                let score = VectorMath.dotProduct(qv, blobData: item.embedding)
                scoredVectors.append((chunkId: item.chunkId, score: score))
            }
        }

        scoredVectors.sort { $0.score > $1.score }
        let topVectors = scoredVectors.prefix(candidateLimit)

        // 3. Reciprocal Rank Fusion (RRF).
        var ftsRankMap: [String: Int] = [:]
        for entry in ftsMatches {
            ftsRankMap[entry.chunkId] = entry.rank
        }

        var vecRankMap: [String: (rank: Int, score: Float)] = [:]
        for (offset, entry) in topVectors.enumerated() {
            vecRankMap[entry.chunkId] = (rank: offset + 1, score: entry.score)
        }

        let allCandidateIds = Set(ftsRankMap.keys).union(vecRankMap.keys)
        var hits: [KnowledgeSearchHit] = []
        hits.reserveCapacity(allCandidateIds.count)

        for cid in allCandidateIds {
            guard let meta = metadataById[cid] else { continue }
            let ftsRank = ftsRankMap[cid]
            let vecInfo = vecRankMap[cid]
            let ftsScore = ftsRank.map { 1.0 / Double(Self.rrfConstant + $0) } ?? 0.0
            let vecRRF = vecInfo.map { 1.0 / Double(Self.rrfConstant + $0.rank) } ?? 0.0
            let combined = ftsScore + vecRRF

            hits.append(KnowledgeSearchHit(
                chunkId: cid,
                documentId: meta.documentId,
                filename: meta.filename,
                heading: meta.heading,
                content: meta.content,
                snippet: Self.makeSnippet(from: meta.content, query: trimmedQuery),
                rrfScore: combined,
                ftsRank: ftsRank,
                vectorScore: vecInfo?.score,
                vectorRank: vecInfo?.rank
            ))
        }

        hits.sort {
            if abs($0.rrfScore - $1.rrfScore) > 1e-9 {
                return $0.rrfScore > $1.rrfScore
            }
            return ($0.vectorScore ?? 0) > ($1.vectorScore ?? 0)
        }

        return Array(hits.prefix(topK))
    }

    // MARK: - Helpers

    private func embedBatched(_ texts: [String]) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        guard let provider = embeddingProvider else {
            return texts.map { VectorMath.localHashedEmbedding(for: $0) }
        }

        var results: [[Float]] = []
        results.reserveCapacity(texts.count)
        var offset = 0
        while offset < texts.count {
            let end = min(texts.count, offset + Self.defaultBatchSize)
            let batch = Array(texts[offset..<end])
            do {
                let vectors = try await provider(batch)
                if vectors.count == batch.count && vectors.allSatisfy({ !$0.isEmpty }) {
                    results.append(contentsOf: vectors.map { VectorMath.normalizeL2($0) })
                } else {
                    results.append(contentsOf: batch.map { VectorMath.localHashedEmbedding(for: $0) })
                }
            } catch {
                results.append(contentsOf: batch.map { VectorMath.localHashedEmbedding(for: $0) })
            }
            offset = end
        }
        return results
    }

    private func embedSingle(_ text: String) async throws -> [Float] {
        let batch = try await embedBatched([text])
        return batch.first ?? VectorMath.localHashedEmbedding(for: text)
    }

    public static func sanitizeFTSQuery(_ raw: String) -> String? {
        let tokens = VectorMath.tokenize(raw).prefix(16)
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"" }.joined(separator: " OR ")
    }

    private static func makeSnippet(from content: String, query: String, maxChars: Int = 240) -> String {
        let singleLine = content.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > maxChars else { return singleLine }

        let terms = VectorMath.tokenize(query)
        let lower = singleLine.lowercased()
        if let firstMatch = terms.compactMap({ lower.range(of: $0)?.lowerBound }).min() {
            let matchOffset = lower.distance(from: lower.startIndex, to: firstMatch)
            let startOffset = max(0, matchOffset - maxChars / 4)
            let startIdx = singleLine.index(singleLine.startIndex, offsetBy: startOffset, limitedBy: singleLine.endIndex) ?? singleLine.startIndex
            let endIdx = singleLine.index(startIdx, offsetBy: maxChars, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
            let prefix = startOffset > 0 ? "..." : ""
            let suffix = endIdx < singleLine.endIndex ? "..." : ""
            return "\(prefix)\(singleLine[startIdx..<endIdx])\(suffix)"
        }

        let endIdx = singleLine.index(singleLine.startIndex, offsetBy: maxChars)
        return "\(singleLine[..<endIdx])..."
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func runMigrations(on dbWriter: any DatabaseWriter) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_knowledge_base") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS kb_collections (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE,
                    description TEXT NOT NULL DEFAULT '',
                    embedding_model TEXT,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS kb_documents (
                    id TEXT PRIMARY KEY,
                    collection_id TEXT NOT NULL REFERENCES kb_collections(id) ON DELETE CASCADE,
                    filename TEXT NOT NULL,
                    source_path TEXT NOT NULL,
                    content_sha256 TEXT NOT NULL,
                    file_size_bytes INTEGER NOT NULL,
                    chunk_count INTEGER NOT NULL DEFAULT 0,
                    indexed_at REAL NOT NULL,
                    UNIQUE(collection_id, source_path)
                );
                CREATE TABLE IF NOT EXISTS kb_chunks (
                    id TEXT PRIMARY KEY,
                    collection_id TEXT NOT NULL REFERENCES kb_collections(id) ON DELETE CASCADE,
                    document_id TEXT NOT NULL REFERENCES kb_documents(id) ON DELETE CASCADE,
                    chunk_index INTEGER NOT NULL,
                    heading TEXT,
                    content TEXT NOT NULL,
                    token_estimate INTEGER NOT NULL,
                    embedding BLOB,
                    embedding_dim INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX IF NOT EXISTS idx_kb_documents_collection ON kb_documents(collection_id);
                CREATE INDEX IF NOT EXISTS idx_kb_chunks_collection_doc ON kb_chunks(collection_id, document_id);
                CREATE VIRTUAL TABLE IF NOT EXISTS kb_chunks_fts USING fts5(content, chunk_id UNINDEXED, collection_id UNINDEXED);
                """)
        }
        try migrator.migrate(dbWriter)
    }
}
