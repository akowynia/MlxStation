import Foundation
import Hummingbird
import MLXCore

public struct TelemetryMiddleware: RouterMiddleware {
    public typealias Context = MLXRequestContext

    private let requestLogRepository: RequestLogRepository
    private let lifecycleManager: ModelLifecycleManager

    public init(
        requestLogRepository: RequestLogRepository,
        lifecycleManager: ModelLifecycleManager
    ) {
        self.requestLogRepository = requestLogRepository
        self.lifecycleManager = lifecycleManager
    }

    public func handle(
        _ request: Request,
        context: MLXRequestContext,
        next: (Request, MLXRequestContext) async throws -> Response
    ) async throws -> Response {
        var mutableContext = context
        mutableContext.requestStartTime = Date()

        await lifecycleManager.touchActive()

        do {
            let response = try await next(request, mutableContext)
            await lifecycleManager.touchActive()
            return response
        } catch {
            await lifecycleManager.touchActive()
            throw error
        }
    }
}
