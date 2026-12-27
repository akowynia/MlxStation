import Foundation
import Testing
@testable import MLXStationApp
@testable import MLXCore

final class MockUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@Suite("UX, Venv, Chat Export & App Updates Tests", .serialized)
struct UXAndDistributionTests {

    @Test func semVerComparisonAndGitHubHostAllowlist() async throws {
        #expect(SemVer.isNewer("v1.2.0", than: "1.1.9") == true)
        #expect(SemVer.isNewer("v0.1.0", than: "0.1.0") == false)
        #expect(SemVer.isNewer("v0.0.9", than: "0.1.0") == false)

        #expect(AppUpdateService.isAllowedGitHubURL(URL(string: "https://api.github.com/repos/a/b/releases/latest")!) == true)
        #expect(AppUpdateService.isAllowedGitHubURL(URL(string: "https://github.com/a/b/releases")!) == true)
        #expect(AppUpdateService.isAllowedGitHubURL(URL(string: "http://github.com/a/b")!) == false)
        #expect(AppUpdateService.isAllowedGitHubURL(URL(string: "https://evil.example.com/release")!) == false)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockUpdateURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = AppUpdateService(session: session)

        MockUpdateURLProtocol.handler = { req in
            let body = #"{"tag_name":"v2.0.0","html_url":"https://github.com/akowynia/MlxStation/releases/tag/v2.0.0","draft":false,"prerelease":false}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        let available = try await service.checkForUpdates(currentVersion: "1.0.0")
        if case .updateAvailable(let info) = available {
            #expect(info.version == "2.0.0")
        } else {
            Issue.record("Expected .updateAvailable")
        }

        // Reject release link pointing outside GitHub domain allowlist
        MockUpdateURLProtocol.handler = { req in
            let body = #"{"tag_name":"v2.0.0","html_url":"https://phishing.example.com/download.dmg","draft":false}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        await #expect(throws: MLXStationError.self) {
            _ = try await service.checkForUpdates(currentVersion: "1.0.0")
        }
    }

    @Test func mlxctlInstallerCreatesSymlinkInLocalBin() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mlx_cli_install_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let fakeBinary = tmpRoot.appendingPathComponent("mlxctl-bin")
        try "#!/bin/sh\necho ok\n".write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let fakeHome = tmpRoot.appendingPathComponent("home", isDirectory: true)
        let localBin = fakeHome.appendingPathComponent(".local/bin").path
        let result = try MLXCTLInstaller.installToLocalBin(
            sourceBinary: fakeBinary,
            homeDirectory: fakeHome,
            environmentPATH: "/usr/bin:\(localBin)"
        )
        #expect(result.isLocalBinInPATH == true)
        #expect(FileManager.default.fileExists(atPath: result.linkURL.path) == true)
    }

    @Test func attachedTextFileAndChatExporterValidation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mlx_chat_ux_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let textFile = tmpDir.appendingPathComponent("sample.swift")
        try "let x = 42\n".write(to: textFile, atomically: true, encoding: .utf8)
        let attached = try AttachedTextFile.load(from: textFile)
        #expect(attached.name == "sample.swift")
        #expect(attached.formattedPromptBlock().contains("let x = 42"))

        // Reject binary file containing null byte
        let binFile = tmpDir.appendingPathComponent("binary.bin")
        try Data([0x01, 0x00, 0x02]).write(to: binFile)
        #expect(throws: MLXStationError.self) {
            _ = try AttachedTextFile.load(from: binFile)
        }

        let msgs = [
            ChatMessageItem(role: .user, content: "Hello"),
            ChatMessageItem(role: .assistant, content: "World")
        ]
        let md = ChatExporter.exportMarkdown(title: "Test Chat", modelId: "qwen", messages: msgs)
        #expect(md.contains("# Test Chat"))
        #expect(md.contains("## User"))
        #expect(md.contains("## Assistant"))

        let jsonData = try ChatExporter.exportJSON(title: "Test Chat", modelId: "qwen", messages: msgs)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? ""
        #expect(jsonStr.contains("\"title\" : \"Test Chat\""))
        #expect(jsonStr.contains("\"content\" : \"World\""))
    }
}
