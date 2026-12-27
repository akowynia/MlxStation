import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore

public struct OpenAIModelItem: Codable, Sendable {
    public let id: String
    public let object: String
    public let created: Int
    public let ownedBy: String

    enum CodingKeys: String, CodingKey {
        case id
        case object
        case created
        case ownedBy = "owned_by"
    }

    public init(id: String, object: String = "model", created: Int = Int(Date().timeIntervalSince1970), ownedBy: String = "mlx-station") {
        self.id = id
        self.object = object
        self.created = created
        self.ownedBy = ownedBy
    }
}

public struct OpenAIModelsResponse: Codable, Sendable {
    public let object: String
    public let data: [OpenAIModelItem]

    public init(object: String = "list", data: [OpenAIModelItem]) {
        self.object = object
        self.data = data
    }
}

public struct OpenAIModelsController: Sendable {
    private let volumeRepository: VolumeRepository

    public init(volumeRepository: VolumeRepository) {
        self.volumeRepository = volumeRepository
    }

    public func listModels(request: Request, context: MLXRequestContext) async throws -> Response {
        let registeredModels = try await volumeRepository.getAllModels()

        var items: [OpenAIModelItem] = []
        var seenIds = Set<String>()

        for model in registeredModels {
            if !seenIds.contains(model.id) {
                seenIds.insert(model.id)
                items.append(OpenAIModelItem(
                    id: model.id,
                    created: Int(model.createdAt.timeIntervalSince1970),
                    ownedBy: "mlx-station"
                ))
            }
        }

        let responseObj = OpenAIModelsResponse(data: items)
        let data = try JSONEncoder().encode(responseObj)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)

        var headers = HTTPFields()
        headers[HTTPField.Name.contentType] = "application/json"
        return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: buffer))
    }
}
