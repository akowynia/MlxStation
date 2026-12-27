import Testing
import Foundation
import MLXCore

@Suite("Knowledge Base Service Tests")
struct KnowledgeBaseServiceTests {

    @Test func testHybridSearchRRFAndLargeDocumentOver512KB() async throws {
        let kb = try KnowledgeBaseService(inMemory: true)
        let col = try await kb.createCollection(name: "engineering", description: "Architecture docs")

        let markdownDoc = """
        # Memory Management
        Apple Silicon uses unified memory architecture shared between CPU and GPU.

        ## Disk KV Cache
        Persistent prompt caching eliminates repeated prefill latency using SHA-256 keys and LRU eviction.
        """
        let res1 = try await kb.ingestRawContent(
            collectionId: col.id,
            filename: "architecture.md",
            content: markdownDoc,
            kind: .markdown
        )
        #expect(res1.status == .inserted)
        #expect(res1.chunkCount >= 2)

        let swiftDoc = """
        public actor VectorIndex {
            public func search(query: [Float]) -> [Int] {
                return []
            }
        }
        """
        let res2 = try await kb.ingestRawContent(
            collectionId: col.id,
            filename: "VectorIndex.swift",
            content: swiftDoc,
            kind: .code
        )
        #expect(res2.status == .inserted)

        // Confirm old 512 KB cap is removed (index ~700 KB text file).
        let repeatedParagraph = "Unrelated archival telemetry log entry describing nominal system state.\n"
        let largeContent = String(repeating: repeatedParagraph, count: 9_800) + "\nSpecialMarker: QuantumCacheAccelerator99\n"
        #expect(largeContent.utf8.count > 650_000)

        let res3 = try await kb.ingestRawContent(
            collectionId: col.id,
            filename: "large_notes.txt",
            content: largeContent,
            kind: .plainText
        )
        #expect(res3.status == .inserted)
        #expect(res3.chunkCount > 100)

        let hits = try await kb.query(collectionId: col.id, query: "Disk KV Cache SHA-256", topK: 3)
        #expect(!hits.isEmpty)
        #expect(hits[0].filename == "architecture.md")
        #expect(hits[0].heading == "Disk KV Cache")
        #expect(hits[0].ftsRank != nil)
        #expect(hits[0].vectorRank != nil)
        #expect(hits[0].rrfScore > 0)

        let markerHits = try await kb.query(collectionId: col.id, query: "QuantumCacheAccelerator99", topK: 2)
        #expect(!markerHits.isEmpty)
        #expect(markerHits[0].filename == "large_notes.txt")
    }

    @Test func testIncrementalReindexingOnModifiedFile() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_kb_reidx_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("notes.md")
        try "# Release\nInitial AlphaTokenValue content.".write(to: fileURL, atomically: true, encoding: .utf8)

        let kb = try KnowledgeBaseService(inMemory: true)
        let col = try await kb.createCollection(name: "notes")

        let first = try await kb.ingestFile(collectionId: col.id, fileURL: fileURL, allowedRootURL: tmpDir)
        #expect(first.status == .inserted)

        let second = try await kb.ingestFile(collectionId: col.id, fileURL: fileURL, allowedRootURL: tmpDir)
        #expect(second.status == .unchanged)
        #expect(second.contentSHA256 == first.contentSHA256)

        try "# Release\nUpdated BetaTokenValue content.".write(to: fileURL, atomically: true, encoding: .utf8)
        let third = try await kb.ingestFile(collectionId: col.id, fileURL: fileURL, allowedRootURL: tmpDir)
        #expect(third.status == .updated)
        #expect(third.contentSHA256 != first.contentSHA256)

        let oldHits = try await kb.query(collectionId: col.id, query: "AlphaTokenValue", topK: 5)
        let newHits = try await kb.query(collectionId: col.id, query: "BetaTokenValue", topK: 5)
        #expect(oldHits.allSatisfy { $0.ftsRank == nil })
        #expect(newHits.first?.ftsRank != nil)
    }

    @Test func testPathValidationRejectsEscapingSymlinkAndTraversal() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx_kb_sec_\(UUID().uuidString)", isDirectory: true)
        let allowedDir = rootDir.appendingPathComponent("allowed", isDirectory: true)
        let outsideFile = rootDir.appendingPathComponent("secret.txt")
        try FileManager.default.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        try "Top secret".write(to: outsideFile, atomically: true, encoding: .utf8)

        let escapingSymlink = allowedDir.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideFile)

        let kb = try KnowledgeBaseService(inMemory: true)
        let col = try await kb.createCollection(name: "sec")

        await #expect(throws: MLXStationError.self) {
            _ = try await kb.ingestFile(collectionId: col.id, fileURL: escapingSymlink, allowedRootURL: allowedDir)
        }

        let traversalURL = allowedDir.appendingPathComponent("../secret.txt")
        #expect(throws: MLXStationError.self) {
            _ = try KnowledgeBaseService.validateDocumentFileURL(traversalURL, within: allowedDir)
        }
    }
}
