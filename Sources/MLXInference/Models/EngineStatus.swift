import Foundation

public enum EngineStatus: Sendable, Equatable {
    case idle
    case loading(progress: Double)
    case ready(modelId: String)
    case generating(tokensPerSecond: Double)
    case error(message: String)
}

