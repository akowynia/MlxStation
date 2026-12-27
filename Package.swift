// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MLXStation",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MLXCore", targets: ["MLXCore"]),
        .library(name: "MLXInference", targets: ["MLXInference"]),
        .library(name: "MLXHub", targets: ["MLXHub"]),
        .library(name: "MLXServer", targets: ["MLXServer"]),
        .executable(name: "mlxctl", targets: ["mlxctl"]),
        .executable(name: "MLXStation", targets: ["MLXStationApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", from: "0.21.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift-examples.git", exact: "2.29.1"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "MLXCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        ),
        .target(
            name: "MLXInference",
            dependencies: [
                "MLXCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLMCommon", package: "mlx-swift-examples"),
                .product(name: "MLXLLM", package: "mlx-swift-examples"),
                .product(name: "MLXEmbedders", package: "mlx-swift-examples"),
                .product(name: "MLXVLM", package: "mlx-swift-examples")
            ]
        ),
        .target(
            name: "MLXHub",
            dependencies: ["MLXCore"]
        ),
        .target(
            name: "MLXServer",
            dependencies: [
                "MLXCore",
                "MLXInference",
                "MLXHub",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        ),
        .testTarget(
            name: "MLXCoreTests",
            dependencies: ["MLXCore"]
        ),
        .testTarget(
            name: "MLXInferenceTests",
            dependencies: [
                "MLXInference",
                "MLXCore"
            ]
        ),
        .testTarget(
            name: "MLXHubTests",
            dependencies: [
                "MLXHub",
                "MLXCore"
            ]
        ),
        .testTarget(
            name: "MLXServerTests",
            dependencies: [
                "MLXServer",
                .product(name: "HummingbirdTesting", package: "hummingbird")
            ]
        ),
        .executableTarget(
            name: "mlxctl",
            dependencies: [
                "MLXCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .testTarget(
            name: "mlxctlTests",
            dependencies: [
                "mlxctl",
                "MLXCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .executableTarget(
            name: "MLXStationApp",
            dependencies: [
                "MLXCore",
                "MLXInference",
                "MLXHub",
                "MLXServer"
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "MLXStationAppTests",
            dependencies: [
                "MLXStationApp",
                "MLXCore",
                "MLXInference",
                "MLXHub",
                "MLXServer"
            ]
        )
    ]
)


