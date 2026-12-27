import Foundation

public struct OllamaModelDetails: Codable, Sendable {
    public let parentModel: String
    public let format: String
    public let family: String
    public let families: [String]?
    public let parameterSize: String
    public let quantizationLevel: String

    enum CodingKeys: String, CodingKey {
        case parentModel = "parent_model"
        case format
        case family
        case families
        case parameterSize = "parameter_size"
        case quantizationLevel = "quantization_level"
    }

    public init(
        parentModel: String = "",
        format: String = "gguf",
        family: String = "mlx",
        families: [String]? = nil,
        parameterSize: String = "unknown",
        quantizationLevel: String = "unknown"
    ) {
        self.parentModel = parentModel
        self.format = format
        self.family = family
        self.families = families
        self.parameterSize = parameterSize
        self.quantizationLevel = quantizationLevel
    }
}

public struct OllamaModelItem: Codable, Sendable {
    public let name: String
    public let model: String
    public let modifiedAt: String
    public let size: Int64
    public let digest: String
    public let details: OllamaModelDetails

    enum CodingKeys: String, CodingKey {
        case name
        case model
        case modifiedAt = "modified_at"
        case size
        case digest
        case details
    }

    public init(
        name: String,
        model: String,
        modifiedAt: String,
        size: Int64,
        digest: String,
        details: OllamaModelDetails
    ) {
        self.name = name
        self.model = model
        self.modifiedAt = modifiedAt
        self.size = size
        self.digest = digest
        self.details = details
    }
}

public struct OllamaTagsResponse: Codable, Sendable {
    public let models: [OllamaModelItem]

    public init(models: [OllamaModelItem]) {
        self.models = models
    }
}

public struct OllamaPullRequest: Codable, Sendable {
    public let name: String
    public let stream: Bool?

    public init(name: String, stream: Bool? = true) {
        self.name = name
        self.stream = stream
    }
}

public struct OllamaPullProgressResponse: Codable, Sendable {
    public let status: String
    public let completed: Int64?
    public let total: Int64?
    public let digest: String?

    public init(status: String, completed: Int64? = nil, total: Int64? = nil, digest: String? = nil) {
        self.status = status
        self.completed = completed
        self.total = total
        self.digest = digest
    }
}

public struct OllamaShowRequest: Codable, Sendable {
    public let name: String?
    public let model: String?

    public init(name: String? = nil, model: String? = nil) {
        self.name = name
        self.model = model
    }
}

public struct OllamaShowResponse: Codable, Sendable {
    public let modelfile: String
    public let parameters: String
    public let template: String
    public let details: OllamaModelDetails

    public init(
        modelfile: String = "",
        parameters: String = "",
        template: String = "{{ .Prompt }}",
        details: OllamaModelDetails = OllamaModelDetails()
    ) {
        self.modelfile = modelfile
        self.parameters = parameters
        self.template = template
        self.details = details
    }
}
