import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct LoRATrainRequest: Decodable, Sendable {
    public let model: String
    public let datasetDirectory: String
    public let adapterName: String
    public let targetPoolId: UUID?
    public let loraRank: Int?
    public let numLayers: Int?
    public let learningRate: Double?
    public let batchSize: Int?
    public let iterations: Int?
    public let useQLoRA: Bool?
    public let stepsPerReport: Int?
    public let stepsPerEval: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case datasetDirectory = "dataset_directory"
        case adapterName = "adapter_name"
        case targetPoolId = "target_pool_id"
        case loraRank = "lora_rank"
        case numLayers = "num_layers"
        case learningRate = "learning_rate"
        case batchSize = "batch_size"
        case iterations
        case useQLoRA = "use_qlora"
        case stepsPerReport = "steps_per_report"
        case stepsPerEval = "steps_per_eval"
    }
}

public struct LoRAFuseRequest: Decodable, Sendable {
    public let model: String
    public let adapterPath: String
    public let outputModelId: String
    public let targetPoolId: UUID?
    public let dequantize: Bool?

    enum CodingKeys: String, CodingKey {
        case model
        case adapterPath = "adapter_path"
        case outputModelId = "output_model_id"
        case targetPoolId = "target_pool_id"
        case dequantize
    }
}

public struct LoRAController: Sendable {
    private let service: LoRATrainingService
    private let modelResolver: ModelResolver
    private let storagePoolManager: StoragePoolManager
    private let baseDirectoryURL: URL

    public init(
        service: LoRATrainingService,
        modelResolver: ModelResolver,
        storagePoolManager: StoragePoolManager,
        baseDirectoryURL: URL
    ) {
        self.service = service
        self.modelResolver = modelResolver
        self.storagePoolManager = storagePoolManager
        self.baseDirectoryURL = baseDirectoryURL
    }

    public func handleListJobs(request: Request, context: MLXRequestContext) async throws -> Response {
        struct JobsResponse: Encodable {
            let jobs: [LoRAJobRecord]
        }
        let jobs = await service.listJobs()
        return try encodeJSON(status: .ok, payload: JobsResponse(jobs: jobs))
    }

    public func handleStartTrain(request: Request, context: MLXRequestContext) async throws -> Response {
        let req = try await request.decode(as: LoRATrainRequest.self, context: context)

        let datasetURL = URL(fileURLWithPath: req.datasetDirectory).standardizedFileURL.resolvingSymlinksInPath()
        guard await isPathWithinPermittedRoots(datasetURL) else {
            return errorJSON(status: .forbidden, message: "Dataset directory must reside inside a registered storage pool or daemon base directory")
        }

        let modelPath: String
        if let resolved = try? await modelResolver.resolve(modelName: req.model),
           let localURL = try? await storagePoolManager.resolveModelPath(modelId: resolved.targetModelId) {
            modelPath = localURL.path
        } else {
            let candidate = URL(fileURLWithPath: req.model).standardizedFileURL
            guard await isPathWithinPermittedRoots(candidate), FileManager.default.fileExists(atPath: candidate.path) else {
                return errorJSON(status: .notFound, message: "Base model not found in registered storage pools")
            }
            modelPath = candidate.path
        }

        let config = LoRATrainingConfig(
            modelId: req.model,
            datasetDirectoryPath: datasetURL.path,
            adapterName: req.adapterName,
            targetPoolId: req.targetPoolId,
            loraRank: req.loraRank ?? 8,
            numLayers: req.numLayers ?? 16,
            learningRate: req.learningRate ?? 1e-5,
            batchSize: req.batchSize ?? 2,
            iterations: req.iterations ?? 200,
            useQLoRA: req.useQLoRA ?? false,
            stepsPerReport: req.stepsPerReport ?? 10,
            stepsPerEval: req.stepsPerEval ?? 50
        )

        do {
            let job = try await service.startTraining(
                config: config,
                modelPath: modelPath,
                storagePoolManager: storagePoolManager
            )
            return try encodeJSON(status: .accepted, payload: job)
        } catch let error as MLXStationError {
            if case .permissionDenied(let msg) = error {
                return errorJSON(status: .forbidden, message: msg)
            }
            return errorJSON(status: .badRequest, message: error.localizedDescription)
        } catch {
            return errorJSON(status: .internalServerError, message: error.localizedDescription)
        }
    }

    public func handleFuse(request: Request, context: MLXRequestContext) async throws -> Response {
        let req = try await request.decode(as: LoRAFuseRequest.self, context: context)
        let adapterURL = URL(fileURLWithPath: req.adapterPath).standardizedFileURL.resolvingSymlinksInPath()
        guard await isPathWithinPermittedRoots(adapterURL) else {
            return errorJSON(status: .forbidden, message: "Adapter path must reside inside a registered storage pool or daemon base directory")
        }

        let modelPath: String
        if let resolved = try? await modelResolver.resolve(modelName: req.model),
           let localURL = try? await storagePoolManager.resolveModelPath(modelId: resolved.targetModelId) {
            modelPath = localURL.path
        } else {
            let candidate = URL(fileURLWithPath: req.model).standardizedFileURL
            guard await isPathWithinPermittedRoots(candidate), FileManager.default.fileExists(atPath: candidate.path) else {
                return errorJSON(status: .notFound, message: "Base model not found in registered storage pools")
            }
            modelPath = candidate.path
        }

        do {
            let fusedPath = try await service.fuseAdapter(
                modelPath: modelPath,
                adapterPath: adapterURL.path,
                outputModelId: req.outputModelId,
                targetPoolId: req.targetPoolId,
                dequantize: req.dequantize ?? false,
                storagePoolManager: storagePoolManager
            )
            struct FuseResponse: Encodable {
                let status: String
                let outputModelId: String
                let path: String
            }
            return try encodeJSON(status: .ok, payload: FuseResponse(status: "completed", outputModelId: req.outputModelId, path: fusedPath))
        } catch let error as MLXStationError {
            if case .permissionDenied(let msg) = error {
                return errorJSON(status: .forbidden, message: msg)
            }
            return errorJSON(status: .badRequest, message: error.localizedDescription)
        } catch {
            return errorJSON(status: .internalServerError, message: error.localizedDescription)
        }
    }

    public func handleCancelJob(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let jobId = context.parameters.get("id")?.removingPercentEncoding, !jobId.isEmpty else {
            return errorJSON(status: .badRequest, message: "Job ID is required")
        }
        let cancelled = await service.cancelJob(id: jobId)
        struct CancelResponse: Encodable {
            let cancelled: Bool
            let id: String
        }
        return try encodeJSON(status: cancelled ? .ok : .notFound, payload: CancelResponse(cancelled: cancelled, id: jobId))
    }

    private func isPathWithinPermittedRoots(_ candidate: URL) async -> Bool {
        var roots: [URL] = [baseDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()]
        if let volumes = try? await storagePoolManager.listVolumes() {
            roots.append(contentsOf: volumes.map { $0.path.standardizedFileURL.resolvingSymlinksInPath() })
        }
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        return roots.contains { root in
            let rootPath = root.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return resolvedCandidate == rootPath || resolvedCandidate.hasPrefix(prefix)
        }
    }

    private func encodeJSON<T: Encodable>(status: HTTPResponse.Status, payload: T) throws -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }

    private func errorJSON(status: HTTPResponse.Status, message: String) -> Response {
        struct ErrPayload: Encodable { let error: String }
        let safe = SecretRedactor.redact(message, maxLength: 400)
        let data = (try? JSONEncoder().encode(ErrPayload(error: safe))) ?? Data("{\"error\":\"Request failed\"}".utf8)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }
}
