import Foundation
import Hummingbird
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference

public struct AudioSpeechRequest: Decodable, Sendable {
    public let model: String
    public let input: String
    public let voice: String?
    public let responseFormat: String?
    public let speed: Double?

    enum CodingKeys: String, CodingKey {
        case model
        case input
        case voice
        case responseFormat = "response_format"
        case speed
    }
}

public struct AudioController: Sendable {
    public static let maxMultipartBytes = 25 * 1024 * 1024 // 25 MB
    private let audioEngine: any AudioEngine

    public init(audioEngine: any AudioEngine) {
        self.audioEngine = audioEngine
    }

    public func handleTranscriptions(request: Request, context: MLXRequestContext) async throws -> Response {
        guard let contentType = request.headers[.contentType],
              let boundary = Self.extractMultipartBoundary(from: contentType) else {
            return errorJSON(status: .badRequest, code: "invalid_request", message: "Expected multipart/form-data Content-Type with boundary")
        }

        let buffer = try await request.body.collect(upTo: Self.maxMultipartBytes)
        let bodyData = Data(buffer: buffer)
        let parts = Self.parseMultipartFormData(data: bodyData, boundary: boundary)

        guard let filePart = parts.first(where: { $0.name == "file" }), !filePart.data.isEmpty else {
            return errorJSON(status: .badRequest, code: "invalid_request", message: "Missing non-empty 'file' form field")
        }

        let model = parts.first(where: { $0.name == "model" })?.textValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "mlx-community/whisper-large-v3-turbo"
        let language = parts.first(where: { $0.name == "language" })?.textValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let responseFormat = parts.first(where: { $0.name == "response_format" })?.textValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "json"
        let filename = filePart.filename ?? "audio.wav"

        do {
            let result = try await audioEngine.transcribe(
                audioData: filePart.data,
                filename: filename,
                model: model,
                language: (language?.isEmpty == true) ? nil : language,
                responseFormat: responseFormat
            )

            switch responseFormat {
            case "text":
                var headers = HTTPFields()
                headers[.contentType] = "text/plain; charset=utf-8"
                return Response(status: .ok, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(string: result.text)))
            case "verbose_json":
                struct VerbosePayload: Encodable {
                    let task: String
                    let language: String?
                    let duration: Double?
                    let text: String
                }
                return try encodeJSON(
                    status: .ok,
                    payload: VerbosePayload(
                        task: "transcribe",
                        language: result.language,
                        duration: result.durationSeconds,
                        text: result.text
                    )
                )
            default:
                struct SimplePayload: Encodable { let text: String }
                return try encodeJSON(status: .ok, payload: SimplePayload(text: result.text))
            }
        } catch let error as AudioEngineError {
            return mapAudioError(error)
        } catch {
            return errorJSON(status: .internalServerError, code: "audio_error", message: error.localizedDescription)
        }
    }

    public func handleSpeech(request: Request, context: MLXRequestContext) async throws -> Response {
        let req = try await request.decode(as: AudioSpeechRequest.self, context: context)
        let model = req.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = req.input.trimmingCharacters(in: .whitespacesAndNewlines)
        let voice = (req.voice ?? "af_heart").trimmingCharacters(in: .whitespacesAndNewlines)
        let format = (req.responseFormat ?? "wav").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let speed = req.speed ?? 1.0

        guard !model.isEmpty else {
            return errorJSON(status: .badRequest, code: "invalid_request", message: "Field 'model' must not be empty")
        }
        guard !input.isEmpty, input.count <= 4096 else {
            return errorJSON(status: .badRequest, code: "invalid_request", message: "Field 'input' must be non-empty and at most 4096 characters")
        }

        do {
            let result = try await audioEngine.synthesizeSpeech(
                model: model,
                input: input,
                voice: voice.isEmpty ? "af_heart" : voice,
                responseFormat: format,
                speed: speed
            )

            var headers = HTTPFields()
            headers[.contentType] = result.contentType
            headers[.contentLength] = String(result.audioData.count)

            let audioData = result.audioData
            let chunkSize = 16_384
            let stream = AsyncStream<ByteBuffer> { continuation in
                var offset = 0
                while offset < audioData.count {
                    let end = min(audioData.count, offset + chunkSize)
                    let slice = audioData.subdata(in: offset..<end)
                    continuation.yield(ByteBuffer(data: slice))
                    offset = end
                }
                continuation.finish()
            }

            return Response(status: .ok, headers: headers, body: ResponseBody(asyncSequence: stream))
        } catch let error as AudioEngineError {
            return mapAudioError(error)
        } catch {
            return errorJSON(status: .internalServerError, code: "audio_error", message: error.localizedDescription)
        }
    }

    private func mapAudioError(_ error: AudioEngineError) -> Response {
        switch error {
        case .mlxAudioNotInstalled(let instructions):
            return unavailableJSON(message: instructions, instructions: instructions)
        case .invalidInput(let message):
            return errorJSON(status: .badRequest, code: "invalid_request", message: message)
        case .processingFailed(let message):
            return errorJSON(status: .internalServerError, code: "audio_processing_failed", message: message)
        }
    }

    private func unavailableJSON(message: String, instructions: String) -> Response {
        struct ErrorDetail: Encodable {
            let message: String
            let type: String
            let code: String
            let installInstructions: String

            enum CodingKeys: String, CodingKey {
                case message
                case type
                case code
                case installInstructions = "install_instructions"
            }
        }
        struct Wrapper: Encodable { let error: ErrorDetail }
        let safeMsg = SecretRedactor.redact(message, maxLength: 512)
        let safeInstr = SecretRedactor.redact(instructions, maxLength: 512)
        let payload = Wrapper(error: ErrorDetail(
            message: safeMsg,
            type: "service_unavailable",
            code: "mlx_audio_not_installed",
            installInstructions: safeInstr
        ))
        let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"error\":{\"code\":\"mlx_audio_not_installed\"}}".utf8)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: .serviceUnavailable, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }

    private func encodeJSON<T: Encodable>(status: HTTPResponse.Status, payload: T) throws -> Response {
        let data = try JSONEncoder().encode(payload)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }

    private func errorJSON(status: HTTPResponse.Status, code: String, message: String) -> Response {
        struct ErrorDetail: Encodable {
            let message: String
            let code: String
        }
        struct Wrapper: Encodable { let error: ErrorDetail }
        let safe = SecretRedactor.redact(message, maxLength: 400)
        let data = (try? JSONEncoder().encode(Wrapper(error: ErrorDetail(message: safe, code: code))))
            ?? Data("{\"error\":{\"message\":\"Request failed\"}}".utf8)
        var headers = HTTPFields()
        headers[.contentType] = "application/json"
        return Response(status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(data: data)))
    }

    // MARK: - Minimal Safe Multipart Parser

    struct MultipartPart {
        let name: String
        let filename: String?
        let data: Data

        var textValue: String? {
            String(data: data, encoding: .utf8)
        }
    }

    static func extractMultipartBoundary(from contentType: String) -> String? {
        let lower = contentType.lowercased()
        guard lower.contains("multipart/form-data") else { return nil }
        let segments = contentType.split(separator: ";")
        for seg in segments {
            let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    static func parseMultipartFormData(data: Data, boundary: String) -> [MultipartPart] {
        let delimiter = Data("--\(boundary)".utf8)
        let crlfCRLF = Data("\r\n\r\n".utf8)
        let lfLF = Data("\n\n".utf8)

        var parts: [MultipartPart] = []
        var searchRange = data.startIndex..<data.endIndex

        var boundaryLocations: [Data.Index] = []
        while let found = data.range(of: delimiter, in: searchRange) {
            boundaryLocations.append(found.lowerBound)
            searchRange = found.upperBound..<data.endIndex
        }

        guard boundaryLocations.count >= 2 else { return parts }

        for i in 0..<(boundaryLocations.count - 1) {
            var partStart = boundaryLocations[i] + delimiter.count
            let partEnd = boundaryLocations[i + 1]
            guard partStart < partEnd else { continue }

            // Skip optional CRLF or LF right after delimiter.
            if data[partStart] == 0x0D && partStart + 1 < partEnd && data[partStart + 1] == 0x0A {
                partStart += 2
            } else if data[partStart] == 0x0A {
                partStart += 1
            } else if data[partStart] == 0x2D && partStart + 1 < partEnd && data[partStart + 1] == 0x2D {
                break // Closing boundary "--"
            }

            let partSlice = data[partStart..<partEnd]
            let headerEndRange: Range<Data.Index>
            if let r = partSlice.range(of: crlfCRLF) {
                headerEndRange = r
            } else if let r = partSlice.range(of: lfLF) {
                headerEndRange = r
            } else {
                continue
            }

            let headerData = partSlice[partSlice.startIndex..<headerEndRange.lowerBound]
            guard let headerString = String(data: headerData, encoding: .utf8) else { continue }

            var bodyEnd = partSlice.endIndex
            if bodyEnd >= headerEndRange.upperBound + 2 &&
                data[bodyEnd - 2] == 0x0D && data[bodyEnd - 1] == 0x0A {
                bodyEnd -= 2
            } else if bodyEnd >= headerEndRange.upperBound + 1 &&
                        data[bodyEnd - 1] == 0x0A {
                bodyEnd -= 1
            }
            let payload = Data(partSlice[headerEndRange.upperBound..<bodyEnd])

            guard let name = extractDispositionParameter(named: "name", from: headerString) else { continue }
            let filename = extractDispositionParameter(named: "filename", from: headerString)
            parts.append(MultipartPart(name: name, filename: filename, data: payload))
        }

        return parts
    }

    private static func extractDispositionParameter(named key: String, from headers: String) -> String? {
        guard let line = headers
            .components(separatedBy: .newlines)
            .first(where: { $0.lowercased().contains("content-disposition:") }) else {
            return nil
        }
        let target = "\(key)=\""
        guard let range = line.range(of: target, options: .caseInsensitive) else { return nil }
        let remainder = line[range.upperBound...]
        guard let endQuote = remainder.firstIndex(of: "\"") else { return nil }
        return String(remainder[..<endQuote])
    }
}
