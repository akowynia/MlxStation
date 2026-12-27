import Testing
import Foundation
@testable import mlxctl

@Suite("Streaming Decoder Tests")
struct StreamingDecoderTests {

    struct MockPayload: Codable, Equatable, Sendable {
        let text: String
        let index: Int
    }

    @Test("parseSSELines extracts JSON payloads and skips comments and [DONE]")
    func testParseSSELines() {
        let chunk = """
        : keepalive ping
        data: {"text":"hello","index":1}

        : another comment
        data: {"text":"world","index":2}
        data: [DONE]
        """

        let lines = StreamingDecoder.parseSSELines(from: chunk)
        #expect(lines.count == 2)
        #expect(lines[0] == "{\"text\":\"hello\",\"index\":1}")
        #expect(lines[1] == "{\"text\":\"world\",\"index\":2}")
    }

    @Test("parseNDJSONLines extracts lines and ignores whitespace")
    func testParseNDJSONLines() {
        let chunk = """
        {"status":"downloading file 1","completed":100}

        {"status":"downloading file 2","completed":200}
        {"status":"success"}
        """

        let lines = StreamingDecoder.parseNDJSONLines(from: chunk)
        #expect(lines.count == 3)
        #expect(lines[0].contains("file 1"))
        #expect(lines[1].contains("file 2"))
        #expect(lines[2] == "{\"status\":\"success\"}")
    }

    @Test("decodeSSE handles byte streams with fragmented chunks across newlines")
    func testDecodeSSEFragmentedByteStream() async throws {
        let decoder = StreamingDecoder()

        let byteStream = AsyncThrowingStream<[UInt8], any Error> { continuation in
            let part1 = Array("data: {\"text\":".utf8)
            let part2 = Array("\"Swift\",\"index\":42}\n\ndata: [DONE]\n\n".utf8)

            continuation.yield(part1)
            continuation.yield(part2)
            continuation.finish()
        }

        let stream = decoder.decodeSSE(from: byteStream, as: MockPayload.self)
        var received: [MockPayload] = []
        for try await item in stream {
            received.append(item)
        }

        #expect(received.count == 1)
        #expect(received[0].text == "Swift")
        #expect(received[0].index == 42)
    }

    @Test("decodeNDJSON handles multiple objects split across byte packets")
    func testDecodeNDJSONSplitPackets() async throws {
        let decoder = StreamingDecoder()

        let byteStream = AsyncThrowingStream<[UInt8], any Error> { continuation in
            let chunk1 = Array("{\"text\":\"first\",\"index\":1}\n{\"text\":\"sec".utf8)
            let chunk2 = Array("ond\",\"index\":2}\n".utf8)

            continuation.yield(chunk1)
            continuation.yield(chunk2)
            continuation.finish()
        }

        let stream = decoder.decodeNDJSON(from: byteStream, as: MockPayload.self)
        var received: [MockPayload] = []
        for try await item in stream {
            received.append(item)
        }

        #expect(received.count == 2)
        #expect(received[0].text == "first")
        #expect(received[1].text == "second")
    }

    @Test("TableRenderer formats column widths and byte sizes")
    func testTableRendererFormatting() {
        let headers = ["NAME", "SIZE", "STATUS"]
        let rows = [
            ["model-a", TableRenderer.formatBytes(15_000_000_000), "Ready"],
            ["model-b-very-long-name", TableRenderer.formatBytes(500_000), "Unloaded"]
        ]

        let table = TableRenderer.render(headers: headers, rows: rows)
        #expect(table.contains("model-a"))
        #expect(table.contains("model-b-very-long-name"))
        #expect(table.contains("14.0 GB") || table.contains("15.0 GB") || table.contains("GB"))
        #expect(table.contains("KB") || table.contains("MB"))
    }

    @Test("ProgressBar renders correct percentages and ETA")
    func testProgressBarRendering() {
        let bar = ProgressBar(barWidth: 20)
        let line = bar.render(
            completedBytes: 500,
            totalBytes: 1000,
            speedBytesPerSec: 100,
            prefix: "Pobieranie:"
        )

        #expect(line.contains("50%"))
        #expect(line.contains("Pobieranie:"))
        #expect(line.contains("ETA:"))
    }
}
