import Foundation
import Darwin

public actor UnixSocketClient {
    private var fileDescriptor: Int32 = -1
    private var readBuffer: String = ""
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init() {}

    deinit {
        if fileDescriptor >= 0 {
            close(fileDescriptor)
        }
    }

    public var isConnected: Bool {
        fileDescriptor >= 0
    }

    public func connect(toSocketPath socketPath: String) throws {
        disconnect()

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let rawPtr = UnsafeMutableRawPointer(ptr)
            _ = pathBytes.withUnsafeBytes { buffer in
                memcpy(rawPtr, buffer.baseAddress, buffer.count)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.connect(fd, sockaddrPtr, addrLen)
            }
        }

        guard connectResult == 0 else {
            let err = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .ECONNREFUSED)
        }

        self.fileDescriptor = fd
        self.readBuffer = ""
    }

    public func disconnect() {
        if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        readBuffer = ""
    }

    public func sendRequest(_ request: IPCRequest) throws {
        guard fileDescriptor >= 0 else {
            throw POSIXError(.ENOTCONN)
        }
        var data = try encoder.encode(request)
        data.append(contentsOf: "\n".utf8)

        let written = data.withUnsafeBytes { rawBuffer in
            write(fileDescriptor, rawBuffer.baseAddress, rawBuffer.count)
        }
        if written < 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func readResponse() throws -> IPCResponse? {
        guard fileDescriptor >= 0 else {
            throw POSIXError(.ENOTCONN)
        }

        while !readBuffer.contains("\n") {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let bytesRead = read(fileDescriptor, &buffer, buffer.count)
            if bytesRead < 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            } else if bytesRead == 0 {
                disconnect()
                return nil
            }
            if let chunk = String(bytes: buffer.prefix(bytesRead), encoding: .utf8) {
                readBuffer.append(chunk)
            }
        }

        if let newlineIndex = readBuffer.firstIndex(of: "\n") {
            let line = String(readBuffer[..<newlineIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            readBuffer.removeSubrange(...newlineIndex)
            if line.isEmpty {
                return try readResponse()
            }
            guard let lineData = line.data(using: .utf8) else {
                return nil
            }
            return try decoder.decode(IPCResponse.self, from: lineData)
        }

        return nil
    }

    public func streamResponses() -> AsyncThrowingStream<IPCResponse, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    while isConnected {
                        if Task.isCancelled {
                            break
                        }
                        if let response = try self.readResponse() {
                            continuation.yield(response)
                            if response.event == "done" || response.event == "aborted" || response.event == "error" {
                                break
                            }
                        } else {
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

