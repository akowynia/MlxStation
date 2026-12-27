import Foundation

public final class InferenceEngineFactory: Sendable {
    public static func createEngine(
        type: EngineType,
        pythonEnvironment: URL? = nil,
        runnerScriptURL: URL? = nil
    ) -> any InferenceEngine {
        switch type {
        case .nativeSwift:
            return MLXSwiftEngine()
        case .pythonMLX:
            return PythonMLXEngine(
                customPythonURL: pythonEnvironment,
                runnerScriptURL: runnerScriptURL
            )
        }
    }

    public static func createAdaptiveEngine(
        pythonEnvironment: URL? = nil,
        runnerScriptURL: URL? = nil
    ) -> any InferenceEngine {
        AdaptiveInferenceEngine(
            customPythonURL: pythonEnvironment,
            runnerScriptURL: runnerScriptURL
        )
    }
}

