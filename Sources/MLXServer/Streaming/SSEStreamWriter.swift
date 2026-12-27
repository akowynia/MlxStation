import Foundation
import NIOCore

public struct SSEStreamWriter: Sendable {
    public static let doneMessage = "data: [DONE]\n\n"

    public static func formatDataString(_ content: String) -> String {
        return "data: \(content)\n\n"
    }

    public static func format<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder()) throws -> String {
        let data = try encoder.encode(value)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return "data: \(jsonString)\n\n"
    }

    public static func formatBuffer<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder(), allocator: ByteBufferAllocator = ByteBufferAllocator()) throws -> ByteBuffer {
        let str = try format(value, encoder: encoder)
        var buffer = allocator.buffer(capacity: str.utf8.count)
        buffer.writeString(str)
        return buffer
    }

    public static func doneBuffer(allocator: ByteBufferAllocator = ByteBufferAllocator()) -> ByteBuffer {
        var buffer = allocator.buffer(capacity: doneMessage.utf8.count)
        buffer.writeString(doneMessage)
        return buffer
    }

    public static func formatEvent<T: Encodable>(event: String, value: T, encoder: JSONEncoder = JSONEncoder()) throws -> String {
        let data = try encoder.encode(value)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return "event: \(event)\ndata: \(jsonString)\n\n"
    }

    public static func formatEventBuffer<T: Encodable>(
        event: String,
        value: T,
        encoder: JSONEncoder = JSONEncoder(),
        allocator: ByteBufferAllocator = ByteBufferAllocator()
    ) throws -> ByteBuffer {
        let str = try formatEvent(event: event, value: value, encoder: encoder)
        var buffer = allocator.buffer(capacity: str.utf8.count)
        buffer.writeString(str)
        return buffer
    }
}
