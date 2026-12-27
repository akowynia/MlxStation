import Foundation
import NIOCore

public struct NDJSONStreamWriter: Sendable {
    public static func format<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder()) throws -> String {
        let data = try encoder.encode(value)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return "\(jsonString)\n"
    }

    public static func formatBuffer<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder(), allocator: ByteBufferAllocator = ByteBufferAllocator()) throws -> ByteBuffer {
        let str = try format(value, encoder: encoder)
        var buffer = allocator.buffer(capacity: str.utf8.count)
        buffer.writeString(str)
        return buffer
    }
}
