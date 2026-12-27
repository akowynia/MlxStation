import Foundation
import Darwin

public enum ServerPortValidationError: Error, Equatable, Sendable {
    case empty
    case invalidFormat
    case outOfRange(min: Int, max: Int)
}

public struct ServerStartupOptions: Sendable, Equatable {
    public let portOverride: Int?
    public let exposeOverride: Bool
    public let validationWarning: String?

    public init(portOverride: Int?, exposeOverride: Bool, validationWarning: String? = nil) {
        self.portOverride = portOverride
        self.exposeOverride = exposeOverride
        self.validationWarning = validationWarning
    }

    public static func fromProcessInfo(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ServerStartupOptions {
        let expose = arguments.contains("--expose")
        var warning: String? = nil
        var resolvedPort: Int? = nil

        if let idx = arguments.firstIndex(of: "--port") {
            if idx + 1 < arguments.count {
                let raw = arguments[idx + 1]
                switch ServerConfiguration.validatePort(raw, allowPrivileged: true) {
                case .success(let parsed):
                    resolvedPort = parsed
                case .failure:
                    warning = "Invalid --port value '\(raw)'. Expected integer between 1 and 65535; ignoring CLI override."
                }
            } else {
                warning = "Missing value after --port flag; ignoring CLI override."
            }
        } else if let eqArg = arguments.first(where: { $0.hasPrefix("--port=") }) {
            let raw = String(eqArg.dropFirst("--port=".count))
            switch ServerConfiguration.validatePort(raw, allowPrivileged: true) {
            case .success(let parsed):
                resolvedPort = parsed
            case .failure:
                warning = "Invalid --port value '\(raw)'. Expected integer between 1 and 65535; ignoring CLI override."
            }
        } else if let envPort = environment["MLX_PORT"], !envPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch ServerConfiguration.validatePort(envPort, allowPrivileged: true) {
            case .success(let parsed):
                resolvedPort = parsed
            case .failure:
                warning = "Invalid MLX_PORT value '\(envPort)'. Expected integer between 1 and 65535; ignoring environment override."
            }
        }

        return ServerStartupOptions(
            portOverride: resolvedPort,
            exposeOverride: expose,
            validationWarning: warning
        )
    }
}

public enum ServerPortProbe {
    public static func checkAvailability(host: String, port: Int) -> Error? {
        guard ServerConfiguration.isValidPort(port, allowPrivileged: true) else {
            return NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(EINVAL),
                userInfo: [NSLocalizedDescriptionKey: "Invalid port number \(port)."]
            )
        }

        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            let code = errno
            return NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
            )
        }
        defer { Darwin.close(sock) }

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(
            sock,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuseAddr,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian

        let bindHost = (host == "0.0.0.0") ? "0.0.0.0" : "127.0.0.1"
        if inet_pton(AF_INET, bindHost, &addr.sin_addr) != 1 {
            addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        }

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if result != 0 {
            let code = errno
            return NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
            )
        }
        return nil
    }
}

public struct ServerConfiguration: Sendable, Equatable {
    public static let defaultPort: Int = 11434
    public static let unprivilegedPortRange: ClosedRange<Int> = 1024...65535
    public static let fullPortRange: ClosedRange<Int> = 1...65535

    public let port: Int
    public let exposeToNetwork: Bool
    public let keepAliveDuration: TimeInterval

    public var host: String {
        exposeToNetwork ? "0.0.0.0" : "127.0.0.1"
    }

    public init(
        port: Int = ServerConfiguration.defaultPort,
        exposeToNetwork: Bool = false,
        keepAliveDuration: TimeInterval = 300
    ) {
        self.port = port
        self.exposeToNetwork = exposeToNetwork
        self.keepAliveDuration = keepAliveDuration
    }

    public static func isValidPort(_ port: Int, allowPrivileged: Bool = false) -> Bool {
        let range = allowPrivileged ? fullPortRange : unprivilegedPortRange
        return range.contains(port)
    }

    public static func validatePort(
        _ raw: String,
        allowPrivileged: Bool = false
    ) -> Result<Int, ServerPortValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }
        // Reject non-ASCII digits, signs, and whitespace inside the token.
        guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return .failure(.invalidFormat)
        }
        let range = allowPrivileged ? fullPortRange : unprivilegedPortRange
        guard let parsed = Int(trimmed), range.contains(parsed) else {
            return .failure(.outOfRange(min: range.lowerBound, max: range.upperBound))
        }
        return .success(parsed)
    }
}
