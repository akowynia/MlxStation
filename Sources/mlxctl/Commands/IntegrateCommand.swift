import Foundation
import ArgumentParser

public enum IntegrationTarget: String, ExpressibleByArgument, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case cursor = "cursor"
    case zed = "zed"
    case cline = "cline"
}

public struct IntegrateCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "integrate",
        abstract: "Generate 1-click configuration snippets for coding agents and editors."
    )

    @Argument(help: "Target tool: claude-code, cursor, zed, or cline.")
    public var target: IntegrationTarget

    @Option(name: .long, help: "Virtual model alias or model ID (default: coder).")
    public var alias: String = "coder"

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434 or MLX_HOST).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Optional API key placeholder (default: mlx-local).")
    public var apiKey: String?

    public init() {}

    public mutating func run() async throws {
        let rawHost = try DaemonHostResolver.resolve(host: host, port: port)
        let effectiveKey = apiKey
            ?? ProcessInfo.processInfo.environment["MLX_STATION_API_KEY"]
            ?? "mlx-local"

        let snippet = Self.generateSnippet(
            target: target,
            host: rawHost,
            alias: alias,
            apiKey: effectiveKey
        )
        print(snippet)
    }

    public static func sanitizeHost(_ rawHost: String) -> String {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        return "http://127.0.0.1:11434"
    }

    public static func generateSnippet(
        target: IntegrationTarget,
        host: String,
        alias: String,
        apiKey: String
    ) -> String {
        let baseURL = sanitizeHost(host)
        let cleanAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "coder"
            : alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "mlx-local"
            : apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let escapedAlias = jsonEscape(cleanAlias)
        let escapedBaseURL = jsonEscape(baseURL)
        let escapedKey = jsonEscape(safeKey)

        switch target {
        case .claudeCode:
            return """
            # Claude Code - Environment variables
            export ANTHROPIC_BASE_URL="\(baseURL)"
            export ANTHROPIC_AUTH_TOKEN="\(safeKey)"
            export ANTHROPIC_MODEL="\(cleanAlias)"

            # Or add to Claude Code settings.json:
            {
              "env": {
                "ANTHROPIC_BASE_URL": "\(escapedBaseURL)",
                "ANTHROPIC_AUTH_TOKEN": "\(escapedKey)",
                "ANTHROPIC_MODEL": "\(escapedAlias)"
              }
            }
            """
        case .cursor:
            return """
            // Cursor -> Settings -> Models -> OpenAI API Key & Override Base URL
            {
              "openAI": {
                "baseURL": "\(escapedBaseURL)/v1",
                "apiKey": "\(escapedKey)",
                "model": "\(escapedAlias)"
              }
            }
            """
        case .zed:
            return """
            // Zed settings.json -> language_models
            {
              "language_models": {
                "openai_compatible": {
                  "MLXStation": {
                    "api_url": "\(escapedBaseURL)/v1",
                    "available_models": [
                      {
                        "name": "\(escapedAlias)",
                        "display_name": "MLXStation (\(escapedAlias))",
                        "max_tokens": 32768
                      }
                    ]
                  }
                }
              }
            }
            """
        case .cline:
            return """
            // Cline -> API Provider: OpenAI Compatible
            {
              "apiProvider": "openai",
              "openAiBaseUrl": "\(escapedBaseURL)/v1",
              "openAiApiKey": "\(escapedKey)",
              "openAiModelId": "\(escapedAlias)"
            }
            """
        }
    }

    private static func jsonEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
