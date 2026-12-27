import Foundation

public enum EngineType: String, Sendable, Codable, CaseIterable {
    case nativeSwift = "native_swift"
    case pythonMLX = "python_mlx"

    public static let pythonManaged = EngineType.pythonMLX
}


