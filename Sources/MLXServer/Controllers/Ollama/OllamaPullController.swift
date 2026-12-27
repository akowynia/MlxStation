import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXHub

public struct OllamaPullController: Sendable {
    private let downloader: HFDownloader

    public init(downloader: HFDownloader) {
        self.downloader = downloader
    }

    public func handlePull(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let pullRequest = try JSONDecoder().decode(OllamaPullRequest.self, from: buffer)

        let isStreaming = pullRequest.stream ?? true
        let downloader = self.downloader
        let modelId = pullRequest.name.replacingOccurrences(of: ":latest", with: "")

        do {
            try StoragePoolManager.validateSafeModelId(modelId)
        } catch {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(
                status: .badRequest,
                headers: headers,
                body: ResponseBody(byteBuffer: ByteBuffer(string: "{\"error\":\"Invalid model identifier\"}"))
            )
        }

        if isStreaming {
            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/x-ndjson"
            headers[HTTPField.Name.cacheControl] = "no-cache"

            let body = ResponseBody(contentLength: nil) { writer in
                let stream = downloader.downloadModel(modelId: modelId)

                for try await progress in stream {
                    let statusLine = OllamaPullProgressResponse(
                        status: "downloading \(progress.currentFileName)",
                        completed: progress.downloadedBytes,
                        total: progress.totalBytes
                    )
                    let buf = try NDJSONStreamWriter.formatBuffer(statusLine)
                    try await writer.write(buf)
                }

                let finalStatus = OllamaPullProgressResponse(status: "success")
                let finalBuf = try NDJSONStreamWriter.formatBuffer(finalStatus)
                try await writer.write(finalBuf)
                try await writer.finish(nil)
            }

            return Response(status: .ok, headers: headers, body: body)
        } else {
            let stream = downloader.downloadModel(modelId: modelId)
            for try await _ in stream {}

            let finalStatus = OllamaPullProgressResponse(status: "success")
            let data = try JSONEncoder().encode(finalStatus)
            var outBuf = ByteBufferAllocator().buffer(capacity: data.count)
            outBuf.writeBytes(data)

            var headers = HTTPFields()
            headers[HTTPField.Name.contentType] = "application/json"
            return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: outBuf))
        }
    }
}
