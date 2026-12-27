import Foundation
import CryptoKit
import MLXCore

public final class ModelChecksumValidator: Sendable {
    public init() {}

    public func computeSHA256(forFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            try? handle.close()
        }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024 // 1 MB buffer

        while true {
            let data = handle.readData(ofLength: chunkSize)
            if data.isEmpty {
                break
            }
            hasher.update(data: data)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func validate(fileAt url: URL, expectedSHA256: String) throws -> Bool {
        let actual = try computeSHA256(forFileAt: url)
        return actual.lowercased() == expectedSHA256.lowercased()
    }
}

