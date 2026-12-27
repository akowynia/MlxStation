import Foundation

public struct StreamingDecoder: Sendable {
    public init() {}

    public static func parseSSELines(from chunk: String) -> [String] {
        var results: [String] = []
        let lines = chunk.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix(":") {
                // SSE comment, ignore
                continue
            }
            if trimmed.hasPrefix("data:") {
                let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" {
                    continue
                }
                if !payload.isEmpty {
                    results.append(payload)
                }
            }
        }
        return results
    }

    public static func parseNDJSONLines(from chunk: String) -> [String] {
        var results: [String] = []
        let lines = chunk.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            results.append(trimmed)
        }
        return results
    }

    public func decodeSSE<T: Decodable & Sendable>(
        from byteStream: AsyncThrowingStream<[UInt8], any Error>,
        as type: T.Type,
        decoder: JSONDecoder = JSONDecoder()
    ) -> AsyncThrowingStream<T, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lineBuffer = ""
                do {
                    for try await chunkBytes in byteStream {
                        guard let chunkStr = String(bytes: chunkBytes, encoding: .utf8) else { continue }
                        lineBuffer += chunkStr

                        while let newlineIndex = lineBuffer.firstIndex(of: "\n") {
                            let rawLine = String(lineBuffer[..<newlineIndex])
                            lineBuffer.removeSubrange(...newlineIndex)

                            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { continue }
                            if trimmed.hasPrefix(":") { continue }
                            if trimmed.hasPrefix("data:") {
                                let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                                if payload == "[DONE]" {
                                    continuation.finish()
                                    return
                                }
                                guard !payload.isEmpty, let payloadData = payload.data(using: .utf8) else { continue }
                                let decoded = try decoder.decode(T.self, from: payloadData)
                                continuation.yield(decoded)
                            }
                        }
                    }

                    let remaining = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if remaining.hasPrefix("data:") {
                        let payload = remaining.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload != "[DONE]" && !payload.isEmpty, let data = payload.data(using: .utf8) {
                            let decoded = try decoder.decode(T.self, from: data)
                            continuation.yield(decoded)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func decodeNDJSON<T: Decodable & Sendable>(
        from byteStream: AsyncThrowingStream<[UInt8], any Error>,
        as type: T.Type,
        decoder: JSONDecoder = JSONDecoder()
    ) -> AsyncThrowingStream<T, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lineBuffer = ""
                do {
                    for try await chunkBytes in byteStream {
                        guard let chunkStr = String(bytes: chunkBytes, encoding: .utf8) else { continue }
                        lineBuffer += chunkStr

                        while let newlineIndex = lineBuffer.firstIndex(of: "\n") {
                            let rawLine = String(lineBuffer[..<newlineIndex])
                            lineBuffer.removeSubrange(...newlineIndex)

                            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { continue }
                            guard let data = trimmed.data(using: .utf8) else { continue }
                            let decoded = try decoder.decode(T.self, from: data)
                            continuation.yield(decoded)
                        }
                    }

                    let remaining = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !remaining.isEmpty, let data = remaining.data(using: .utf8) {
                        let decoded = try decoder.decode(T.self, from: data)
                        continuation.yield(decoded)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
