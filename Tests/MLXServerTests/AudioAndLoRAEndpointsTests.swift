import Testing
import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import NIOCore
import MLXCore
import MLXInference
import MLXServer

@Suite("Audio & LoRA Endpoints Integration Tests")
struct AudioAndLoRAEndpointsTests {

    private func buildMultipartBody(boundary: String, model: String, language: String, filename: String, fileBytes: Data) -> ByteBuffer {
        var body = Data()
        func append(_ s: String) { body.append(Data(s.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append("\(model)\r\n")

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
        append("\(language)\r\n")

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(fileBytes)
        append("\r\n--\(boundary)--\r\n")

        return ByteBuffer(data: body)
    }

    @Test func testAudioEndpointsReturn200WhenAvailable() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let audioEngine = MockAudioEngine(available: true)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: MockInferenceEngine(tokensToEmit: []),
            audioEngine: audioEngine
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            // TTS /v1/audio/speech
            var speechHeaders = HTTPFields()
            speechHeaders[.contentType] = "application/json"
            let speechRes = try await client.execute(
                uri: "/v1/audio/speech",
                method: .post,
                headers: speechHeaders,
                body: ByteBuffer(string: "{\"model\":\"kokoro\",\"input\":\"Hello world\",\"voice\":\"af_heart\",\"response_format\":\"wav\"}")
            )
            #expect(speechRes.status == .ok)
            #expect(speechRes.headers[.contentType] == "audio/wav")
            #expect(speechRes.body.readableBytes > 0)

            // STT /v1/audio/transcriptions
            let boundary = "MLXTestBoundary123"
            var sttHeaders = HTTPFields()
            sttHeaders[.contentType] = "multipart/form-data; boundary=\(boundary)"
            let multipart = buildMultipartBody(
                boundary: boundary,
                model: "whisper-local",
                language: "pl",
                filename: "clip.wav",
                fileBytes: Data("RIFFfakeaudio".utf8)
            )
            let sttRes = try await client.execute(
                uri: "/v1/audio/transcriptions",
                method: .post,
                headers: sttHeaders,
                body: multipart
            )
            #expect(sttRes.status == .ok)
            let bodyStr = String(buffer: sttRes.body)
            #expect(bodyStr.contains("Hello from mock STT"))
        }

        await daemon.shutdown()
    }

    @Test func testAudioEndpointsReturn503WithInstructionsWhenMLXAudioMissing() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let missingAudio = MockAudioEngine(available: false)
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            daemon: daemon,
            engine: MockInferenceEngine(tokensToEmit: []),
            audioEngine: missingAudio
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var speechHeaders = HTTPFields()
            speechHeaders[.contentType] = "application/json"
            let speechRes = try await client.execute(
                uri: "/v1/audio/speech",
                method: .post,
                headers: speechHeaders,
                body: ByteBuffer(string: "{\"model\":\"kokoro\",\"input\":\"Hello\"}")
            )
            #expect(speechRes.status == .serviceUnavailable)
            let speechBody = String(buffer: speechRes.body)
            #expect(speechBody.contains("mlx_audio_not_installed"))
            #expect(speechBody.contains("Settings"))

            let boundary = "MLXTestBoundary503"
            var sttHeaders = HTTPFields()
            sttHeaders[.contentType] = "multipart/form-data; boundary=\(boundary)"
            let sttRes = try await client.execute(
                uri: "/v1/audio/transcriptions",
                method: .post,
                headers: sttHeaders,
                body: buildMultipartBody(
                    boundary: boundary,
                    model: "whisper",
                    language: "en",
                    filename: "sample.wav",
                    fileBytes: Data("RIFFfake".utf8)
                )
            )
            #expect(sttRes.status == .serviceUnavailable)
            let sttBody = String(buffer: sttRes.body)
            #expect(sttBody.contains("mlx_audio_not_installed"))
            #expect(sttBody.contains("Settings"))
        }

        await daemon.shutdown()
    }

    @Test func testSecurityRoleClassificationForAudioVsLoRA() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let securityConfig = SecurityConfiguration(
            requireAuthOnLocalhost: true,
            exposeToNetwork: false,
            tokenValidator: { token in
                if token == "admin-token" { return .admin }
                if token == "infer-token" { return .inference }
                return .none
            }
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 11434),
            securityConfiguration: securityConfig,
            daemon: daemon,
            engine: MockInferenceEngine(tokensToEmit: []),
            audioEngine: MockAudioEngine(available: true)
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var inferHeaders = HTTPFields()
            inferHeaders[.contentType] = "application/json"
            inferHeaders[.authorization] = "Bearer infer-token"

            // Inference role CAN call /v1/audio/speech
            let audioRes = try await client.execute(
                uri: "/v1/audio/speech",
                method: .post,
                headers: inferHeaders,
                body: ByteBuffer(string: "{\"model\":\"kokoro\",\"input\":\"Test\"}")
            )
            #expect(audioRes.status == .ok)

            // Inference role MUST be denied /api/lora/jobs
            let deniedJobs = try await client.execute(
                uri: "/api/lora/jobs",
                method: .get,
                headers: inferHeaders
            )
            #expect(deniedJobs.status == .forbidden)

            // Admin role CAN access /api/lora/jobs
            var adminHeaders = HTTPFields()
            adminHeaders[.authorization] = "Bearer admin-token"
            let jobsRes = try await client.execute(
                uri: "/api/lora/jobs",
                method: .get,
                headers: adminHeaders
            )
            #expect(jobsRes.status == .ok)
            #expect(String(buffer: jobsRes.body).contains("\"jobs\""))
        }

        await daemon.shutdown()
    }
}
