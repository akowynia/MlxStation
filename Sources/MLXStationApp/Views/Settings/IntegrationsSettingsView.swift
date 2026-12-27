import SwiftUI
import AppKit
import MLXServer
import MLXInference

public enum IntegrationSnippetTarget: String, CaseIterable, Identifiable {
    case claudeCode = "claude-code"
    case cursor = "cursor"
    case zed = "zed"
    case cline = "cline"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor"
        case .zed: return "Zed"
        case .cline: return "Cline"
        }
    }
}

public struct IntegrationsSettingsView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var aliasInput: String = "coder"
    @UIState private var primaryModelId: String = ""
    @UIState private var fallbackModelId: String = ""
    @UIState private var fallbackOnMemoryWarning: Bool = true
    @UIState private var temperatureOverride: String = ""
    @UIState private var maxTokensOverride: String = ""
    @UIState private var routingError: String? = nil

    @UIState private var selectedTarget: IntegrationSnippetTarget = .claudeCode
    @UIState private var selectedSnippetAlias: String = "coder"
    @UIState private var copiedFeedback: Bool = false

    private let presetAliases = ["coder", "fast", "vision", "default"]

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var serverBaseURL: String {
        let port = environment.serverState.port
        return "http://127.0.0.1:\(port)"
    }

    private var generatedSnippet: String {
        let alias = selectedSnippetAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "coder"
            : selectedSnippetAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        switch selectedTarget {
        case .claudeCode:
            return """
            export ANTHROPIC_BASE_URL="\(serverBaseURL)"
            export ANTHROPIC_AUTH_TOKEN="mlx-local"
            export ANTHROPIC_MODEL="\(alias)"
            """
        case .cursor:
            return """
            {
              "openAI": {
                "baseURL": "\(serverBaseURL)/v1",
                "apiKey": "mlx-local",
                "model": "\(alias)"
              }
            }
            """
        case .zed:
            return """
            {
              "language_models": {
                "openai_compatible": {
                  "MLXStation": {
                    "api_url": "\(serverBaseURL)/v1",
                    "available_models": [
                      {
                        "name": "\(alias)",
                        "display_name": "MLXStation (\(alias))",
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
            {
              "apiProvider": "openai",
              "openAiBaseUrl": "\(serverBaseURL)/v1",
              "openAiApiKey": "mlx-local",
              "openAiModelId": "\(alias)"
            }
            """
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Smart Routing Aliases Card
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "integrations.routing.title"))
                        .font(.title3)
                        .fontWeight(.semibold)
                    Text(String(localized: "integrations.routing.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    ForEach(presetAliases, id: \.self) { preset in
                        Button(preset) {
                            aliasInput = preset
                            selectedSnippetAlias = preset
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        TextField(String(localized: "integrations.routing.alias_placeholder"), text: $aliasInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 150)

                        Picker(String(localized: "integrations.routing.primary_model"), selection: $primaryModelId) {
                            Text(String(localized: "chat.select_model")).tag("")
                            ForEach(environment.registeredModels) { model in
                                Text(model.id).tag(model.id)
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Picker(String(localized: "integrations.routing.fallback_model"), selection: $fallbackModelId) {
                            Text(String(localized: "integrations.routing.no_fallback")).tag("")
                            ForEach(environment.registeredModels) { model in
                                Text(model.id).tag(model.id)
                            }
                        }

                        Toggle(String(localized: "integrations.routing.fallback_memory"), isOn: $fallbackOnMemoryWarning)
                            .toggleStyle(.checkbox)
                    }

                    HStack(spacing: 10) {
                        TextField(String(localized: "integrations.routing.temp_optional"), text: $temperatureOverride)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                        TextField(String(localized: "integrations.routing.max_tokens_optional"), text: $maxTokensOverride)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160)
                        Spacer()
                        Button(String(localized: "settings.security.save_btn")) {
                            saveAlias()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(aliasInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || primaryModelId.isEmpty)
                    }
                }

                if let err = routingError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if environment.routingAliases.isEmpty {
                    Text(String(localized: "integrations.routing.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(environment.routingAliases) { route in
                            HStack(spacing: 8) {
                                Text(route.alias)
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.blue)

                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                Text(route.primaryModelId)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if let fallback = route.fallbackModelId {
                                    Text("(\(String(localized: "inspector.badge.fallback")): \(fallback))")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                Button {
                                    selectedSnippetAlias = route.alias
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help(String(localized: "integrations.snippets.use_alias"))

                                Button(role: .destructive) {
                                    Task {
                                        await environment.deleteRoutingAlias(route.alias)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(8)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )

            // 1-Click Snippet Generator Card
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "integrations.snippets.title"))
                        .font(.title3)
                        .fontWeight(.semibold)
                    Text(String(localized: "integrations.snippets.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Picker("", selection: $selectedTarget) {
                        ForEach(IntegrationSnippetTarget.allCases) { target in
                            Text(target.displayName).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField(String(localized: "integrations.routing.alias_placeholder"), text: $selectedSnippetAlias)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(generatedSnippet, forType: .string)
                        copiedFeedback = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            await MainActor.run {
                                copiedFeedback = false
                            }
                        }
                    } label: {
                        Label(
                            copiedFeedback ? String(localized: "integrations.snippets.copied") : String(localized: "chat.markdown.copy"),
                            systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Text(generatedSnippet)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                    )
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )

            // MCP Servers Summary Card
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "integrations.mcp.title"))
                    .font(.title3)
                    .fontWeight(.semibold)
                Text(String(format: String(localized: "integrations.mcp.summary_format"), environment.mcpServers.count, environment.mcpTools.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )
        }
        .task {
            await environment.refreshRoutingAliases()
            await environment.refreshMCPState()
            if primaryModelId.isEmpty {
                primaryModelId = environment.registeredModels.first?.id ?? ""
            }
        }
    }

    private func saveAlias() {
        routingError = nil
        let temp = Float(temperatureOverride.trimmingCharacters(in: .whitespaces))
        let maxTok = Int(maxTokensOverride.trimmingCharacters(in: .whitespaces))
        let override: RoutingProfileOverride? = (temp != nil || maxTok != nil)
            ? RoutingProfileOverride(temperature: temp, maxTokens: maxTok)
            : nil

        let route = ModelAliasRoute(
            alias: aliasInput,
            primaryModelId: primaryModelId,
            fallbackModelId: fallbackModelId.isEmpty ? nil : fallbackModelId,
            profileOverride: override,
            fallbackOnMemoryWarning: fallbackOnMemoryWarning
        )

        Task {
            do {
                try await environment.saveRoutingAlias(route)
                await MainActor.run {
                    self.selectedSnippetAlias = route.alias
                    self.routingError = nil
                }
            } catch {
                await MainActor.run {
                    self.routingError = error.localizedDescription
                }
            }
        }
    }
}
