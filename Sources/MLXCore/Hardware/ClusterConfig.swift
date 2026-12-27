import Foundation

public enum DistributedBackend: String, Codable, Sendable, CaseIterable, Identifiable {
    case ring = "ring"
    case mpi = "mpi"
    case jaccl = "jaccl"

    public var id: String { rawValue }
}

public enum ClusterTransport: String, Codable, Sendable, CaseIterable, Identifiable {
    case thunderbolt = "thunderbolt"
    case lan = "lan"

    public var id: String { rawValue }

    public var bandwidthScalingFactor: Double {
        switch self {
        case .thunderbolt: return 0.72
        case .lan: return 0.45
        }
    }
}

public struct ClusterNodeConfig: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var hostname: String
    public var ipAddress: String
    public var memoryGB: Double
    public var isLocal: Bool
    public var sshUser: String?

    public init(
        id: UUID = UUID(),
        hostname: String,
        ipAddress: String,
        memoryGB: Double,
        isLocal: Bool = false,
        sshUser: String? = nil
    ) {
        self.id = id
        self.hostname = hostname
        self.ipAddress = ipAddress
        self.memoryGB = memoryGB
        self.isLocal = isLocal
        self.sshUser = sshUser
    }

    public func sshTarget() -> String {
        if let user = sshUser?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty {
            return "\(user)@\(ipAddress)"
        }
        return ipAddress
    }
}

public struct ClusterConfig: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var backend: DistributedBackend
    public var transport: ClusterTransport
    public var nodes: [ClusterNodeConfig]

    public init(
        isEnabled: Bool = false,
        backend: DistributedBackend = .ring,
        transport: ClusterTransport = .thunderbolt,
        nodes: [ClusterNodeConfig] = []
    ) {
        self.isEnabled = isEnabled
        self.backend = backend
        self.transport = transport
        self.nodes = nodes
    }

    public var totalClusterMemoryBytes: UInt64 {
        let totalGB = nodes.reduce(0.0) { $0 + max(0.0, $1.memoryGB) }
        return UInt64(totalGB * 1024.0 * 1024.0 * 1024.0)
    }

    public func validate() throws {
        let allowedHostChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:")
        let allowedUserChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

        for node in nodes {
            guard !node.hostname.isEmpty,
                  !node.hostname.contains("\0"),
                  !node.hostname.contains(".."),
                  node.hostname.unicodeScalars.allSatisfy({ allowedHostChars.contains($0) }) else {
                throw MLXStationError.permissionDenied("Invalid cluster node hostname")
            }
            guard !node.ipAddress.isEmpty,
                  !node.ipAddress.contains("\0"),
                  !node.ipAddress.contains(".."),
                  node.ipAddress.unicodeScalars.allSatisfy({ allowedHostChars.contains($0) }) else {
                throw MLXStationError.permissionDenied("Invalid cluster node IP address")
            }
            if let user = node.sshUser, !user.isEmpty {
                guard !user.contains("\0"),
                      !user.contains(".."),
                      user.unicodeScalars.allSatisfy({ allowedUserChars.contains($0) }) else {
                    throw MLXStationError.permissionDenied("Invalid SSH user for cluster node")
                }
            }
            guard node.memoryGB > 0 && node.memoryGB <= 4096 else {
                throw MLXStationError.invalidState("Cluster node memory must be between 1 and 4096 GB")
            }
        }
    }

    /// Generates an `mlx.launch` compatible JSON hostfile after strict node validation.
    public func generateHostfileJSON() throws -> Data {
        try validate()
        guard nodes.count >= 2 else {
            throw MLXStationError.invalidState("Distributed cluster requires at least 2 nodes")
        }

        struct HostfileEntry: Encodable {
            let ssh: String
            let ips: [String]
        }

        let entries = nodes.map { node in
            HostfileEntry(
                ssh: node.isLocal ? node.hostname : node.sshTarget(),
                ips: [node.ipAddress]
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(entries)
    }

    /// Builds process arguments for launching a distributed worker via `mlx.launch` with no shell interpolation.
    public func buildMLXLaunchArguments(
        hostfilePath: String,
        runnerScriptPath: String,
        socketPath: String
    ) throws -> [String] {
        try validate()
        guard !hostfilePath.contains("\0"), !runnerScriptPath.contains("\0"), !socketPath.contains("\0") else {
            throw MLXStationError.permissionDenied("Invalid distributed launch argument")
        }
        return [
            "-m", "mlx.launch",
            "--backend", backend.rawValue,
            "--hostfile", hostfilePath,
            runnerScriptPath,
            "--socket", socketPath
        ]
    }

    public static func checkNodeReachability(_ node: ClusterNodeConfig) async -> (reachable: Bool, detail: String) {
        if node.isLocal {
            return (true, "Local node ready")
        }
        let config = ClusterConfig(isEnabled: true, nodes: [node])
        do {
            try config.validate()
        } catch {
            return (false, SecretRedactor.redact(error.localizedDescription, maxLength: 200))
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=3",
            "-o", "StrictHostKeyChecking=accept-new",
            node.sshTarget(),
            "true"
        ]
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, "SSH reachable")
            }
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Unreachable"
            return (false, SecretRedactor.redact(errText.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: 200))
        } catch {
            return (false, SecretRedactor.redact(error.localizedDescription, maxLength: 200))
        }
    }
}
