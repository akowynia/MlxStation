import Foundation
import Darwin

public struct DiskSpaceTracker: Sendable {
    public static func querySpace(at url: URL) -> (totalSpaceBytes: Int64, freeSpaceBytes: Int64)? {
        let path = url.standardizedFileURL.path
        var stat = statfs()
        guard statfs(path, &stat) == 0 else {
            return nil
        }

        let blockSize = Int64(stat.f_bsize)
        let total = Int64(stat.f_blocks) * blockSize
        let free = Int64(stat.f_bavail) * blockSize

        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let importantFree = values.volumeAvailableCapacityForImportantUsage {
            let totalCap = values.volumeTotalCapacity.map { Int64($0) } ?? total
            return (totalSpaceBytes: totalCap, freeSpaceBytes: importantFree)
        }

        return (totalSpaceBytes: total, freeSpaceBytes: free)
    }

    public static func isVolumeAvailable(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        var stat = statfs()
        return statfs(url.path, &stat) == 0
    }

    public static func fileSystemType(at url: URL) -> String {
        let path = url.standardizedFileURL.path
        var stat = statfs()
        guard statfs(path, &stat) == 0 else {
            return "Unknown"
        }
        let fsName = withUnsafePointer(to: &stat.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { cStr in
                String(cString: cStr)
            }
        }
        let cleaned = fsName.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Unknown" : cleaned.uppercased()
    }
}

