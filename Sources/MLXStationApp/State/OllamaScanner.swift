import Foundation

public struct OllamaDetectedModel: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let baseName: String
    public let tag: String
    public let manifestURL: URL
    public let recommendedMLXModel: String
    public var isImported: Bool
    public var estimatedSizeBytes: Int64

    public init(
        name: String,
        baseName: String,
        tag: String,
        manifestURL: URL,
        recommendedMLXModel: String,
        isImported: Bool = false,
        estimatedSizeBytes: Int64 = 0
    ) {
        self.name = name
        self.baseName = baseName
        self.tag = tag
        self.manifestURL = manifestURL
        self.recommendedMLXModel = recommendedMLXModel
        self.isImported = isImported
        self.estimatedSizeBytes = estimatedSizeBytes
    }
}

public struct OllamaScanner: Sendable {
    public init() {}

    public static func defaultManifestsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ollama")
            .appendingPathComponent("models")
            .appendingPathComponent("manifests")
    }

    public static func resolveManifestsDirectory(customPath: String? = nil) -> URL {
        guard let customPath else { return defaultManifestsDirectory() }
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultManifestsDirectory() }

        let base = URL(fileURLWithPath: trimmed).standardizedFileURL
        if base.lastPathComponent == "manifests" {
            return base
        }
        let manifestsSub = base.appendingPathComponent("manifests")
        if FileManager.default.fileExists(atPath: manifestsSub.path) {
            return manifestsSub
        }
        let modelsManifests = base.appendingPathComponent("models").appendingPathComponent("manifests")
        if FileManager.default.fileExists(atPath: modelsManifests.path) {
            return modelsManifests
        }
        return base
    }

    public func isOllamaInstalled(customPath: String? = nil) -> Bool {
        let dir = Self.resolveManifestsDirectory(customPath: customPath)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func scanModels(
        installedMLXModelIds: Set<String> = [],
        customPath: String? = nil
    ) -> [OllamaDetectedModel] {
        let root = Self.resolveManifestsDirectory(customPath: customPath)
        guard FileManager.default.fileExists(atPath: root.path) else {
            return []
        }

        var detected: [OllamaDetectedModel] = []
        let fileManager = FileManager.default

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        for case let fileURL as URL in enumerator {
            guard let isFile = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, isFile else {
                continue
            }

            let pathComponents = fileURL.pathComponents
            let rootComponents = root.pathComponents
            guard pathComponents.count > rootComponents.count else { continue }

            let relativeParts = Array(pathComponents[rootComponents.count...])
            if relativeParts.count >= 2 {
                let tag = relativeParts.last ?? "latest"
                let modelParts = relativeParts.dropLast()
                let baseName = modelParts.last ?? "model"
                let fullName = "\(baseName):\(tag)"

                let recommendedMLX = Self.mapToMLX(baseName: baseName, tag: tag)
                let isAlreadyInstalled = installedMLXModelIds.contains(recommendedMLX)

                let estimatedSize = Self.parseManifestSize(fileURL: fileURL)

                detected.append(OllamaDetectedModel(
                    name: fullName,
                    baseName: baseName,
                    tag: tag,
                    manifestURL: fileURL,
                    recommendedMLXModel: recommendedMLX,
                    isImported: isAlreadyInstalled,
                    estimatedSizeBytes: estimatedSize
                ))
            }
        }

        return detected.sorted { $0.name < $1.name }
    }

    public static func mapToMLX(baseName: String, tag: String) -> String {
        let b = baseName.lowercased()
        let t = tag.lowercased()

        if b.contains("gemma4") {
            if t.contains("e2b") { return "mlx-community/gemma-4-e2b-it-4bit" }
            if t.contains("e4b") { return "mlx-community/gemma-4-e4b-it-4bit" }
            if t.contains("12b") { return "mlx-community/gemma-4-12b-it-4bit" }
            if t.contains("26b") { return "mlx-community/gemma-4-26b-a4b-it-4bit" }
            if t.contains("31b") { return "mlx-community/gemma-4-31b-it-4bit" }
            return "mlx-community/gemma-4-e4b-it-4bit"
        }

        if b.contains("qwen3.5") {
            if t.contains("4b") { return "mlx-community/Qwen3.5-4B-MLX-4bit" }
            if t.contains("9b") { return "mlx-community/Qwen3.5-9B-MLX-4bit" }
            if t.contains("27b") { return "mlx-community/Qwen3.5-27B-MLX-4bit" }
            return "mlx-community/Qwen3.5-9B-MLX-4bit"
        }

        if b.contains("qwen2.5-coder") {
            if t.contains("1.5b") { return "mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit" }
            if t.contains("7b") || t == "latest" { return "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit" }
            if t.contains("14b") { return "mlx-community/Qwen2.5-Coder-14B-Instruct-4bit" }
            if t.contains("32b") { return "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit" }
            return "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit"
        }

        if b.contains("qwen2.5") {
            if t.contains("7b") || t == "latest" { return "mlx-community/Qwen2.5-7B-Instruct-4bit" }
            if t.contains("14b") { return "mlx-community/Qwen2.5-14B-Instruct-4bit" }
            if t.contains("32b") { return "mlx-community/Qwen2.5-32B-Instruct-4bit" }
            return "mlx-community/Qwen2.5-7B-Instruct-4bit"
        }

        if b.contains("llama3.2") {
            if t.contains("1b") { return "mlx-community/Llama-3.2-1B-Instruct-4bit" }
            return "mlx-community/Llama-3.2-3B-Instruct-4bit"
        }

        if b.contains("llama3.3") {
            return "mlx-community/Llama-3.3-70B-Instruct-4bit"
        }

        if b.contains("llama3.1") || b == "llama3" {
            if t.contains("70b") { return "mlx-community/Meta-Llama-3.1-70B-Instruct-4bit" }
            return "mlx-community/Meta-Llama-3.1-8B-Instruct-4bit"
        }

        if b.contains("deepseek-r1") {
            if t.contains("14b") { return "mlx-community/DeepSeek-R1-Distill-Qwen-14B-4bit" }
            if t.contains("32b") { return "mlx-community/DeepSeek-R1-Distill-Qwen-32B-4bit" }
            return "mlx-community/DeepSeek-R1-Distill-Qwen-7B-4bit"
        }

        if b.contains("gemma2") {
            if t.contains("2b") { return "mlx-community/gemma-2-2b-it-4bit" }
            if t.contains("27b") { return "mlx-community/gemma-2-27b-it-4bit" }
            return "mlx-community/gemma-2-9b-it-4bit"
        }

        if b.contains("ministral") {
            return "mlx-community/Ministral-3-8B-Instruct-2512-4bit"
        }

        if b.contains("mistral") {
            return "mlx-community/Mistral-7B-Instruct-v0.3-4bit"
        }

        if b.contains("phi4") {
            return "mlx-community/phi-4-4bit"
        }

        if b.contains("phi3") {
            return "mlx-community/Phi-3-mini-4k-instruct-4bit"
        }

        return "mlx-community/\(baseName.capitalized)-4bit"
    }

    private static func parseManifestSize(fileURL: URL) -> Int64 {
        guard let data = try? Data(contentsOf: fileURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]] else {
            return 0
        }

        var total: Int64 = 0
        for layer in layers {
            if let size = layer["size"] as? Int64 {
                total += size
            } else if let sizeNum = layer["size"] as? NSNumber {
                total += sizeNum.int64Value
            }
        }
        return total
    }
}
