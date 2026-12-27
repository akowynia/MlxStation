import Foundation

public struct HFModelLFS: Sendable, Codable, Equatable {
    public let sha256: String?
    public let size: Int64?
    public let pointerSize: Int64?

    enum CodingKeys: String, CodingKey {
        case sha256
        case size
        case pointerSize
    }

    public init(sha256: String? = nil, size: Int64? = nil, pointerSize: Int64? = nil) {
        self.sha256 = sha256
        self.size = size
        self.pointerSize = pointerSize
    }
}

public struct HFModelSibling: Sendable, Codable, Equatable {
    public let rfilename: String
    public let size: Int64?
    public let lfs: HFModelLFS?

    enum CodingKeys: String, CodingKey {
        case rfilename
        case size
        case lfs
    }

    public init(rfilename: String, size: Int64? = nil, lfs: HFModelLFS? = nil) {
        self.rfilename = rfilename
        self.size = size
        self.lfs = lfs
    }

    public var effectiveSize: Int64 {
        if let s = size, s > 0 {
            return s
        }
        if let ls = lfs?.size, ls > 0 {
            return ls
        }
        return 0
    }
}

