import Testing
import Foundation
import GRDB
@testable import MLXHub
@testable import MLXCore

final class MockDownloaderURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        guard let handler = MockDownloaderURLProtocol.requestHandler else {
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

@Suite("Downloader Integration Tests", .serialized)
struct DownloaderIntegrationTests {

    @Test("ModelChecksumValidator verifies file hashes")
    func testChecksumValidation() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let testFile = tempDir.appendingPathComponent("test_checksum_\(UUID().uuidString).bin")
        let content = "Hello MLX Station Checksum Validator".data(using: .utf8)!
        try content.write(to: testFile)

        defer {
            try? FileManager.default.removeItem(at: testFile)
        }

        let validator = ModelChecksumValidator()
        let computed = try validator.computeSHA256(forFileAt: testFile)
        #expect(!computed.isEmpty)

        // Matching hash
        let matches = try validator.validate(fileAt: testFile, expectedSHA256: computed)
        #expect(matches == true)

        // Mismatched hash
        let mismatched = try validator.validate(fileAt: testFile, expectedSHA256: "0000000000000000000000000000000000000000000000000000000000000000")
        #expect(mismatched == false)
    }

    @Test("DownloadTaskTracker tracks progress and resume tokens")
    func testTrackerProgressAndResume() async {
        let tracker = DownloadTaskTracker(modelId: "mlx-community/test", totalBytes: 1000)

        await tracker.setCurrentFile("weights.safetensors")
        await tracker.addBytes(250)

        let p = await tracker.currentProgress()
        #expect(p.modelId == "mlx-community/test")
        #expect(p.downloadedBytes == 250)
        #expect(p.totalBytes == 1000)
        #expect(p.fractionCompleted == 0.25)
        #expect(p.currentFileName == "weights.safetensors")

        // Test resume data management
        let dummyResume = "dummy_resume_token".data(using: .utf8)!
        await tracker.saveResumeData(dummyResume, forFileName: "weights.safetensors")

        let retrieved = await tracker.getResumeData(forFileName: "weights.safetensors")
        #expect(retrieved == dummyResume)

        await tracker.clearResumeData(forFileName: "weights.safetensors")
        let cleared = await tracker.getResumeData(forFileName: "weights.safetensors")
        #expect(cleared == nil)
    }

    @Test("DownloadTaskTracker aggregates concurrent per-file in-flight bytes")
    func testTrackerConcurrentPerFileBytes() async {
        let tracker = DownloadTaskTracker(modelId: "mlx-community/concurrent", totalBytes: 1000)

        await tracker.updateInFlightBytes(forFileName: "shard-1.safetensors", bytesWritten: 200)
        await tracker.updateInFlightBytes(forFileName: "shard-2.safetensors", bytesWritten: 300)
        let mid = await tracker.currentProgress()
        #expect(mid.downloadedBytes == 500)
        #expect(mid.fractionCompleted == 0.5)

        await tracker.markFileCompleted(fileName: "shard-1.safetensors", totalFileBytes: 400)
        await tracker.resetInFlightBytes(forFileName: "shard-2.safetensors")
        let after = await tracker.currentProgress()
        #expect(after.downloadedBytes == 400)
    }

    @Test("HFDownloader enforces preflight disk space check")
    func testPreflightDiskCheck() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbURL = tempDir.appendingPathComponent("hub_test_\(UUID().uuidString).sqlite")
        let poolDir = tempDir.appendingPathComponent("pool_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: poolDir, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(at: poolDir)
        }

        let db = try DatabaseManager(databaseURL: dbURL)
        let volRepo = VolumeRepository(databaseManager: db)
        let poolMgr = StoragePoolManager(volumeRepository: volRepo)

        let registeredVolume = try await poolMgr.registerPool(path: poolDir, alias: "TestPool", isDefault: true)
        let poolId = registeredVolume.id

        // Mock HF client returning model larger than any disk (e.g. 100 Terabytes)
        let hugeModelJSON = """
        {
            "id": "mlx-community/Huge-Model-70B",
            "author": "mlx-community",
            "downloads": 100,
            "likes": 50,
            "siblings": [
                {
                    "rfilename": "model.safetensors",
                    "size": 100000000000000
                }
            ]
        }
        """.data(using: .utf8)!

        MockDownloaderURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, hugeModelJSON)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDownloaderURLProtocol.self]
        let session = URLSession(configuration: config)

        let hubClient = HFHubClient(session: session)
        let downloader = HFDownloader(
            storagePoolManager: poolMgr,
            volumeRepository: volRepo,
            hubClient: hubClient,
            session: session
        )

        let stream = downloader.downloadModel(modelId: "mlx-community/Huge-Model-70B", targetPoolId: poolId)

        var didCatchInsufficientDiskSpace = false
        do {
            for try await _ in stream {
                Issue.record("Download should fail preflight space check")
            }
            Issue.record("Stream should have thrown insufficientDiskSpace")
        } catch let err as MLXStationError {
            if case .insufficientDiskSpace = err {
                didCatchInsufficientDiskSpace = true
            } else {
                Issue.record("Expected insufficientDiskSpace, got: \(err)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(didCatchInsufficientDiskSpace == true)
    }

    @Test("HFDownloader rejects path traversal in modelId and rfilename")
    func testPathTraversalRejection() async throws {
        let tempDir = FileManager.default.temporaryDirectory
        let dbURL = tempDir.appendingPathComponent("hub_sec_\(UUID().uuidString).sqlite")
        let poolDir = tempDir.appendingPathComponent("pool_sec_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: poolDir, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(at: poolDir)
        }

        let db = try DatabaseManager(databaseURL: dbURL)
        let volRepo = VolumeRepository(databaseManager: db)
        let poolMgr = StoragePoolManager(volumeRepository: volRepo)
        let registeredVolume = try await poolMgr.registerPool(path: poolDir, alias: "SecPool", isDefault: true)

        let evilCardJSON = """
        {
            "id": "mlx-community/Evil-Model",
            "author": "mlx-community",
            "downloads": 1,
            "likes": 1,
            "siblings": [
                {
                    "rfilename": "../../outside_pwned.txt",
                    "size": 10
                }
            ]
        }
        """.data(using: .utf8)!

        MockDownloaderURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, evilCardJSON)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDownloaderURLProtocol.self]
        let session = URLSession(configuration: config)
        let hubClient = HFHubClient(session: session)
        let downloader = HFDownloader(
            storagePoolManager: poolMgr,
            volumeRepository: volRepo,
            hubClient: hubClient,
            session: session
        )

        var badModelRejected = false
        do {
            for try await _ in downloader.downloadModel(modelId: "../outside", targetPoolId: registeredVolume.id) {}
        } catch MLXStationError.permissionDenied {
            badModelRejected = true
        }
        #expect(badModelRejected == true)

        var badRfilenameRejected = false
        do {
            for try await _ in downloader.downloadModel(modelId: "mlx-community/Evil-Model", targetPoolId: registeredVolume.id) {}
        } catch MLXStationError.permissionDenied {
            badRfilenameRejected = true
        }
        #expect(badRfilenameRejected == true)
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("outside_pwned.txt").path) == false)

        await db.shutdown()
    }
}
