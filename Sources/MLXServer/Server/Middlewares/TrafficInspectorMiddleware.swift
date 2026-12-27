import Foundation
import Hummingbird
import MLXCore

/// Lightweight middleware capturing timing, routing, and Tool Bridge diagnostics
/// for inference API routes without impacting non-inference endpoints.
public struct TrafficInspectorMiddleware: RouterMiddleware {
    public typealias Context = MLXRequestContext

    private static let inspectedEndpoints: Set<String> = [
        "/v1/chat/completions",
        "/v1/completions",
        "/v1/messages",
        "/v1/embeddings",
        "/api/chat",
        "/api/generate",
        "/api/embed",
        "/api/embeddings"
    ]

    private let store: TrafficInspectorStore
    private let isPrivacyModeEnabled: @Sendable () -> Bool

    public init(
        store: TrafficInspectorStore,
        isPrivacyModeEnabled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.store = store
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    public func handle(
        _ request: Request,
        context: MLXRequestContext,
        next: (Request, MLXRequestContext) async throws -> Response
    ) async throws -> Response {
        let path = request.uri.path
        guard Self.inspectedEndpoints.contains(path) else {
            return try await next(request, context)
        }

        let collector = TrafficTraceCollector()
        var updatedContext = context
        updatedContext.traceCollector = collector
        let startTime = updatedContext.requestStartTime

        do {
            let response = try await next(request, updatedContext)
            let snapshot = collector.snapshot()
            if !snapshot.deferredToStream {
                let elapsedMs = max(0.0, Date().timeIntervalSince(startTime) * 1000.0)
                let timings = snapshot.timings.map { existing in
                    TrafficTimings(
                        queueMs: existing.queueMs,
                        prefillMs: existing.prefillMs,
                        decodeMs: existing.decodeMs,
                        ttftMs: existing.ttftMs,
                        totalMs: existing.totalMs > 0 ? existing.totalMs : elapsedMs,
                        cacheHitRatio: existing.cacheHitRatio,
                        promptTokens: existing.promptTokens,
                        completionTokens: existing.completionTokens,
                        cachedPromptTokens: existing.cachedPromptTokens
                    )
                } ?? TrafficTimings(totalMs: elapsedMs)

                let trace = TrafficTraceRecord(
                    timestamp: startTime,
                    method: request.method.rawValue,
                    endpoint: path,
                    model: snapshot.model,
                    resolvedModel: snapshot.resolvedModel,
                    routingAlias: snapshot.routingAlias,
                    usedFallbackModel: snapshot.usedFallbackModel,
                    statusCode: response.status.code,
                    clientApp: updatedContext.clientApp,
                    isStreaming: snapshot.isStreaming,
                    privacyRedacted: isPrivacyModeEnabled(),
                    timings: timings,
                    toolBridge: snapshot.toolBridge,
                    errorMessage: snapshot.errorMessage
                )
                await store.record(trace, privacyMode: isPrivacyModeEnabled())
            }
            return response
        } catch {
            let snapshot = collector.snapshot()
            let elapsedMs = max(0.0, Date().timeIntervalSince(startTime) * 1000.0)
            let statusCode: Int
            if let httpError = error as? HTTPError {
                statusCode = httpError.status.code
            } else {
                statusCode = 500
            }
            let errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 2048)

            let trace = TrafficTraceRecord(
                timestamp: startTime,
                method: request.method.rawValue,
                endpoint: path,
                model: snapshot.model,
                resolvedModel: snapshot.resolvedModel,
                routingAlias: snapshot.routingAlias,
                usedFallbackModel: snapshot.usedFallbackModel,
                statusCode: statusCode,
                clientApp: updatedContext.clientApp,
                isStreaming: snapshot.isStreaming,
                privacyRedacted: isPrivacyModeEnabled(),
                timings: snapshot.timings ?? TrafficTimings(totalMs: elapsedMs),
                toolBridge: snapshot.toolBridge,
                errorMessage: errorMessage
            )
            await store.record(trace, privacyMode: isPrivacyModeEnabled())
            throw error
        }
    }
}
