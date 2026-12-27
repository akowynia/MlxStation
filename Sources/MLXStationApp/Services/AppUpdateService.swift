import Foundation
import MLXCore

public struct SemVer: Comparable, Sendable, Equatable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
        let components = core.split(separator: ".").map(String.init)
        guard !components.isEmpty, components.count <= 3,
              let maj = Int(components[0]) else {
            return nil
        }
        let minVal = components.count > 1 ? Int(components[1]) : 0
        let patVal = components.count > 2 ? Int(components[2]) : 0
        guard let min = minVal, let pat = patVal, maj >= 0, min >= 0, pat >= 0 else {
            return nil
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    public static func isNewer(_ remote: String, than current: String) -> Bool {
        guard let r = SemVer(parsing: remote), let c = SemVer(parsing: current) else {
            return false
        }
        return r > c
    }
}

public struct AppUpdateReleaseInfo: Sendable, Equatable {
    public let tagName: String
    public let version: String
    public let htmlURL: URL
    public let publishedAt: String?
    public let body: String?

    public init(tagName: String, version: String, htmlURL: URL, publishedAt: String?, body: String?) {
        self.tagName = tagName
        self.version = version
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.body = body
    }
}

public enum AppUpdateCheckResult: Sendable, Equatable {
    case upToDate(currentVersion: String)
    case updateAvailable(AppUpdateReleaseInfo)
}

private struct GitHubReleaseDTO: Decodable {
    let tagName: String
    let htmlUrl: String
    let publishedAt: String?
    let body: String?
    let draft: Bool?
    let prerelease: Bool?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlUrl = "html_url"
        case publishedAt = "published_at"
        case body
        case draft
        case prerelease
    }
}

public actor AppUpdateService {
    public static let allowedHosts: Set<String> = ["api.github.com", "github.com"]
    public static let defaultRepositorySlug = "akowynia/MlxStation"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        if let shortVer = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !shortVer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return shortVer
        }
        return "0.1.0"
    }

    public static func isAllowedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return allowedHosts.contains(host)
    }

    public static func buildLatestReleaseURL(repositorySlug: String) throws -> URL {
        let trimmed = repositorySlug.trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = trimmed.split(separator: "/").map(String.init)
        guard segments.count == 2,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw MLXStationError.invalidState("Invalid repository slug for update check")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(segments[0])/\(segments[1])/releases/latest"
        guard let url = components.url, isAllowedGitHubURL(url) else {
            throw MLXStationError.invalidState("Blocked non-GitHub update URL")
        }
        return url
    }

    public func checkForUpdates(
        currentVersion: String = AppUpdateService.currentAppVersion(),
        repositorySlug: String = AppUpdateService.defaultRepositorySlug
    ) async throws -> AppUpdateCheckResult {
        let url = try Self.buildLatestReleaseURL(repositorySlug: repositorySlug)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15.0
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MLXStation/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MLXStationError.downloadFailed("Invalid update server response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MLXStationError.downloadFailed("Update server returned HTTP \(http.statusCode)")
        }

        let dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        guard dto.draft != true else {
            return .upToDate(currentVersion: currentVersion)
        }
        guard let releaseURL = URL(string: dto.htmlUrl), Self.isAllowedGitHubURL(releaseURL) else {
            throw MLXStationError.permissionDenied("Rejected release link outside GitHub")
        }

        let normalizedRemote = dto.tagName.hasPrefix("v") || dto.tagName.hasPrefix("V")
            ? String(dto.tagName.dropFirst())
            : dto.tagName

        if SemVer.isNewer(dto.tagName, than: currentVersion) {
            return .updateAvailable(
                AppUpdateReleaseInfo(
                    tagName: dto.tagName,
                    version: normalizedRemote,
                    htmlURL: releaseURL,
                    publishedAt: dto.publishedAt,
                    body: dto.body
                )
            )
        }
        return .upToDate(currentVersion: currentVersion)
    }
}

public struct MLXCTLInstallResult: Sendable, Equatable {
    public let linkURL: URL
    public let targetURL: URL
    public let isLocalBinInPATH: Bool
}

public enum MLXCTLInstaller {
    public static func locateMLXCTLBinary(bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let execDir = bundle.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("mlxctl"))
            candidates.append(execDir.appendingPathComponent("../Resources/mlxctl").standardizedFileURL)
        }
        if let resDir = bundle.resourceURL {
            candidates.append(resDir.appendingPathComponent("mlxctl"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent(".build/debug/mlxctl"))
        candidates.append(cwd.appendingPathComponent(".build/release/mlxctl"))

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static func installToLocalBin(
        sourceBinary: URL? = locateMLXCTLBinary(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environmentPATH: String? = ProcessInfo.processInfo.environment["PATH"]
    ) throws -> MLXCTLInstallResult {
        guard let binary = sourceBinary else {
            throw MLXStationError.invalidState("Could not locate compiled 'mlxctl' executable.")
        }

        let fm = FileManager.default
        let localBinDir = homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        if !fm.fileExists(atPath: localBinDir.path) {
            try fm.createDirectory(at: localBinDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }

        let linkURL = localBinDir.appendingPathComponent("mlxctl", isDirectory: false)
        if fm.fileExists(atPath: linkURL.path) || (try? fm.attributesOfItem(atPath: linkURL.path)) != nil {
            try fm.removeItem(at: linkURL)
        }
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: binary)

        let pathEntries = (environmentPATH ?? "").split(separator: ":").map(String.init)
        let inPATH = pathEntries.contains(localBinDir.path) || pathEntries.contains("~/.local/bin")
        return MLXCTLInstallResult(linkURL: linkURL, targetURL: binary, isLocalBinInPATH: inPATH)
    }
}
