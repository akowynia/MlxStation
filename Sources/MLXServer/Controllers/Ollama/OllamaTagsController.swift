import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore

public struct OllamaTagsController: Sendable {
    private let volumeRepository: VolumeRepository

    public init(volumeRepository: VolumeRepository) {
        self.volumeRepository = volumeRepository
    }

    public func listTags(request: Request, context: MLXRequestContext) async throws -> Response {
        let models = try await volumeRepository.getAllModels()
        let isoFormatter = ISO8601DateFormatter()

        let items: [OllamaModelItem] = models.map { model in
            let tag = model.id.contains(":") ? model.id : "\(model.id):latest"
            let quant = model.quantization ?? "4bit"
            let family = model.id.lowercased().contains("qwen") ? "qwen2" :
                         (model.id.lowercased().contains("llama") ? "llama" : "mlx")

            return OllamaModelItem(
                name: tag,
                model: tag,
                modifiedAt: isoFormatter.string(from: model.createdAt),
                size: model.sizeBytes,
                digest: "sha256:\(abs(model.id.hashValue))",
                details: OllamaModelDetails(
                    parentModel: "",
                    format: "mlx",
                    family: family,
                    families: [family],
                    parameterSize: "unknown",
                    quantizationLevel: quant
                )
            )
        }

        let responseObj = OllamaTagsResponse(models: items)
        let data = try JSONEncoder().encode(responseObj)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }

    public func showModel(request: Request, context: MLXRequestContext) async throws -> Response {
        let buffer = try await request.body.collect(upTo: context.maxUploadSize)
        let showRequest = try JSONDecoder().decode(OllamaShowRequest.self, from: buffer)
        let modelName = showRequest.name ?? showRequest.model ?? ""
        let cleanName = modelName.replacingOccurrences(of: ":latest", with: "")

        let model = try await volumeRepository.getModel(id: cleanName)
        let quant = model?.quantization ?? "4bit"
        let family = cleanName.lowercased().contains("qwen") ? "qwen2" : "mlx"

        let details = OllamaModelDetails(
            parentModel: "",
            format: "mlx",
            family: family,
            families: [family],
            parameterSize: "unknown",
            quantizationLevel: quant
        )

        let responseObj = OllamaShowResponse(
            modelfile: "FROM \(cleanName)\nPARAMETER stop <|im_end|>",
            parameters: "stop \"<|im_end|>\"",
            template: "{{ if .System }}<|im_start|>system\n{{ .System }}<|im_end|>\n{{ end }}{{ if .Prompt }}<|im_start|>user\n{{ .Prompt }}<|im_end|>\n{{ end }}<|im_start|>assistant\n{{ .Response }}<|im_end|>",
            details: details
        )

        let data = try JSONEncoder().encode(responseObj)
        var outBuffer = ByteBufferAllocator().buffer(capacity: data.count)
        outBuffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: outBuffer))
    }
}
