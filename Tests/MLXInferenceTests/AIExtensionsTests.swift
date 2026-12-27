import Foundation
import Testing
@testable import MLXInference
@testable import MLXCore

@Suite("AI Extensions & Multimodal Validation Tests")
struct AIExtensionsTests {

    @Test func imageAttachmentValidationEnforcesMIMEBytesAndSSRFProtection() throws {
        // Minimal valid 1x1 PNG bytes
        let pngBytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52
        ]
        let pngBase64 = Data(pngBytes).base64EncodedString()
        let validPNG = try ImageAttachment.validated(dataURLOrBase64: "data:image/png;base64,\(pngBase64)")
        #expect(validPNG.mimeType == "image/png")

        // JPEG header bytes
        let jpegBytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]
        let validJPEG = try ImageAttachment.validated(
            dataURLOrBase64: Data(jpegBytes).base64EncodedString(),
            mimeTypeHint: "image/jpeg"
        )
        #expect(validJPEG.mimeType == "image/jpeg")

        // Reject file:// and http:// schemes
        #expect(throws: MLXStationError.self) {
            _ = try ImageAttachment.validated(dataURLOrBase64: "file:///etc/passwd")
        }
        #expect(throws: MLXStationError.self) {
            _ = try ImageAttachment.validated(dataURLOrBase64: "https://example.com/secret.png")
        }

        // Reject MIME mismatch (JPEG bytes declared as PNG)
        #expect(throws: MLXStationError.self) {
            _ = try ImageAttachment.validated(
                dataURLOrBase64: Data(jpegBytes).base64EncodedString(),
                mimeTypeHint: "image/png"
            )
        }

        // Reject non-image binary payload
        let textBase64 = Data("plain text".utf8).base64EncodedString()
        #expect(throws: MLXStationError.self) {
            _ = try ImageAttachment.validated(dataURLOrBase64: textBase64)
        }

        // Reject oversized >10 MB payload
        let oversized = Data(count: ImageAttachment.maxDecodedBytes + 1).base64EncodedString()
        #expect(throws: MLXStationError.self) {
            _ = try ImageAttachment.validated(dataURLOrBase64: oversized)
        }
    }

    @Test func modelConversionValidationRejectsInvalidBitsAndTraversal() throws {
        let poolId = UUID()
        let poolRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mlx_conv_pool_\(poolId.uuidString)")
        try FileManager.default.createDirectory(at: poolRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: poolRoot) }

        let badBits = ModelConversionRequest(
            sourceModel: "mlx-community/test",
            targetModelId: "local-mlx/out",
            bits: 5,
            groupSize: 64,
            targetPoolId: poolId
        )
        #expect(throws: MLXStationError.self) {
            _ = try ModelConversionValidation.validateAndResolveDestination(request: badBits, volumeRoot: poolRoot)
        }

        let traversalTarget = ModelConversionRequest(
            sourceModel: "mlx-community/test",
            targetModelId: "../../outside",
            bits: 4,
            groupSize: 64,
            targetPoolId: poolId
        )
        #expect(throws: MLXStationError.self) {
            _ = try ModelConversionValidation.validateAndResolveDestination(request: traversalTarget, volumeRoot: poolRoot)
        }

        let valid = ModelConversionRequest(
            sourceModel: "meta-llama/Llama-3.2-1B",
            targetModelId: "local-mlx/llama-3.2-1b-4bit",
            bits: 4,
            groupSize: 64,
            targetPoolId: poolId
        )
        let resolved = try ModelConversionValidation.validateAndResolveDestination(request: valid, volumeRoot: poolRoot)
        #expect(resolved.relativePath == "local-mlx/llama-3.2-1b-4bit")
        let args = ModelConversionValidation.buildArguments(
            source: resolved.source,
            destinationURL: resolved.destinationURL,
            bits: 4,
            groupSize: 64
        )
        #expect(args.contains("mlx_lm.convert"))
        #expect(args.contains("4"))
    }

    @Test func generationParametersPreserveResponseFormatFields() throws {
        let params = GenerationParameters(
            temperature: 0.2,
            responseFormatType: "json_schema",
            responseJsonSchema: "{\"type\":\"object\"}"
        ).sanitized()
        #expect(params.responseFormatType == "json_schema")
        #expect(params.responseJsonSchema == "{\"type\":\"object\"}")

        let encoded = try JSONEncoder().encode(params)
        let decoded = try JSONDecoder().decode(GenerationParameters.self, from: encoded)
        #expect(decoded.responseFormatType == "json_schema")
        #expect(decoded.responseJsonSchema == "{\"type\":\"object\"}")
    }

    @Test func runnerScriptCopiesAreByteIdentical() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourcesRunner = packageRoot
            .appendingPathComponent("Sources")
            .appendingPathComponent("PythonRuntime")
            .appendingPathComponent("runner.py")
        let appResourceRunner = packageRoot
            .appendingPathComponent("Sources")
            .appendingPathComponent("MLXStationApp")
            .appendingPathComponent("Resources")
            .appendingPathComponent("runner.py")

        let data1 = try Data(contentsOf: sourcesRunner)
        let data2 = try Data(contentsOf: appResourceRunner)
        #expect(data1 == data2)
        #expect(!data1.isEmpty)
    }
}
