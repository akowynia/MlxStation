import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import MLXInference
import MLXCore
import MLXServer

public enum MCPApprovalDecision: Sendable {
    case allowOnce
    case allowInSession
    case deny
}

public struct MCPPendingToolApproval: Identifiable, Sendable {
    public let id: UUID
    public let toolCall: CanonicalToolCall
    public let serverName: String
    public let originalToolName: String
    public let argumentsPreview: String

    public init(
        id: UUID = UUID(),
        toolCall: CanonicalToolCall,
        serverName: String,
        originalToolName: String,
        argumentsPreview: String
    ) {
        self.id = id
        self.toolCall = toolCall
        self.serverName = serverName
        self.originalToolName = originalToolName
        self.argumentsPreview = argumentsPreview
    }
}

public struct ChatToolCallEntry: Identifiable, Sendable {
    public let id: UUID
    public let toolName: String
    public let serverName: String
    public let argumentsJSON: String
    public var resultText: String?
    public var isError: Bool
    public var status: String

    public init(
        id: UUID = UUID(),
        toolName: String,
        serverName: String,
        argumentsJSON: String,
        resultText: String? = nil,
        isError: Bool = false,
        status: String = "pending"
    ) {
        self.id = id
        self.toolName = toolName
        self.serverName = serverName
        self.argumentsJSON = argumentsJSON
        self.resultText = resultText
        self.isError = isError
        self.status = status
    }
}

public struct AttachedTextFile: Identifiable, Sendable, Equatable {
    public static let maxBytes = 512 * 1024 // 512 KB

    public let id: UUID
    public let name: String
    public let content: String
    public let byteCount: Int

    public init(id: UUID = UUID(), name: String, content: String, byteCount: Int) {
        self.id = id
        self.name = name
        self.content = content
        self.byteCount = byteCount
    }

    public static func load(from url: URL) throws -> AttachedTextFile {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? Int64) ?? 0
        guard size > 0, size <= Int64(maxBytes) else {
            throw MLXStationError.invalidState("Attached file exceeds 512 KB limit or is empty")
        }
        let data = try Data(contentsOf: url)
        guard !data.contains(0), let utf8 = String(data: data, encoding: .utf8) else {
            throw MLXStationError.invalidState("Binary or non-UTF8 files cannot be attached as text context")
        }
        return AttachedTextFile(name: url.lastPathComponent, content: utf8, byteCount: data.count)
    }

    public func formattedPromptBlock() -> String {
        "[Attached file: \(name)]\n```\n\(content)\n```"
    }
}

public enum ChatExporter {
    public static func exportMarkdown(title: String, modelId: String, messages: [ChatMessageItem]) -> String {
        var lines: [String] = [
            "# \(title)",
            "",
            "- **Model:** `\(modelId)`",
            "- **Exported:** \(ISO8601DateFormatter().string(from: Date()))",
            ""
        ]
        for msg in messages {
            let roleTitle = msg.role == .user ? "User" : (msg.role == .assistant ? "Assistant" : "System")
            lines.append("## \(roleTitle)")
            lines.append("")
            lines.append(msg.content)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    public static func exportJSON(title: String, modelId: String, messages: [ChatMessageItem]) throws -> Data {
        struct ExportPayload: Encodable {
            struct ExportMessage: Encodable {
                let id: String
                let role: String
                let content: String
                let timestamp: String
            }
            let title: String
            let model: String
            let exportedAt: String
            let messages: [ExportMessage]
        }

        let formatter = ISO8601DateFormatter()
        let payload = ExportPayload(
            title: title,
            model: modelId,
            exportedAt: formatter.string(from: Date()),
            messages: messages.map {
                ExportPayload.ExportMessage(
                    id: $0.id.uuidString,
                    role: $0.role.rawValue,
                    content: $0.content,
                    timestamp: formatter.string(from: $0.timestamp)
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }
}

public struct ChatInterfaceView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var sessions: [ChatSessionRecord] = []
    @UIState private var activeSessionId: String? = nil
    @UIState private var showHistorySidebar: Bool = true
    @UIState private var renamingSessionId: String? = nil
    @UIState private var renamingTitle: String = ""

    @UIState private var messages: [ChatMessageItem] = []
    @UIState private var inputText: String = ""
    @UIState private var isGenerating: Bool = false
    @UIState private var currentTPS: Double = 0.0
    @UIState private var currentTTFT: Double?
    @UIState private var generatedTokenCount: Int = 0
    @UIState private var generationTask: Task<Void, Never>?
    @UIState private var selectedModelId: String = ""
    @UIState private var isLoadingModel: Bool = false
    @UIState private var loadErrorMessage: String? = nil

    @UIState private var temperature: Double = 0.7
    @UIState private var topP: Double = 0.9
    @UIState private var maxTokens: Int = 2048
    @UIState private var showParametersSheet: Bool = false
    @UIState private var showFullModelConfigSheet: Bool = false
    @UIState private var defaultsSavedFeedback: Bool = false
    @UIState private var pendingImages: [ImageAttachment] = []
    @UIState private var pendingTextFiles: [AttachedTextFile] = []
    @UIState private var editingMessage: ChatMessageItem? = nil

    // MCP Client & Tool Approval State
    @UIState private var showMCPPopover: Bool = false
    @UIState private var mcpServerNameInput: String = ""
    @UIState private var mcpTransportInput: MCPTransportType = .stdio
    @UIState private var mcpCommandInput: String = ""
    @UIState private var mcpArgsInput: String = ""
    @UIState private var mcpEndpointInput: String = ""
    @UIState private var mcpStatusError: String? = nil
    @UIState private var sessionApprovedMCPTools: Set<String> = []
    @UIState private var pendingMCPApproval: MCPPendingToolApproval? = nil
    @UIState private var approvalContinuation: CheckedContinuation<MCPApprovalDecision, Never>? = nil
    @UIState private var chatToolEntries: [ChatToolCallEntry] = []

    // Local RAG State
    @UIState private var pinnedCollectionId: String? = nil

    // Audio STT/TTS State
    @UIState private var isRecordingAudio: Bool = false
    @UIState private var isTranscribingAudio: Bool = false
    @UIState private var audioRecorderEngine: AVAudioEngine? = nil
    @UIState private var recordedAudioURL: URL? = nil
    @UIState private var recordedAudioFile: AVAudioFile? = nil
    @UIState private var audioPlayer: AVAudioPlayer? = nil
    @UIState private var isSynthesizingSpeech: Bool = false

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var activeSession: ChatSessionRecord? {
        sessions.first(where: { $0.id == activeSessionId })
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Collapsible Chat History Sidebar
            if showHistorySidebar {
                chatHistorySidebar
                    .frame(width: 230)
                Divider()
            }

            // Main Chat Area
            VStack(spacing: 0) {
                topNavigationBar
                Divider()

                if let errorMsg = loadErrorMessage {
                    errorMessageBanner(errorMsg)
                }

                // Model mismatch banner if session was with a different model
                if let session = activeSession,
                   !session.modelId.isEmpty,
                   let active = environment.activeModel,
                   active != session.modelId {
                    modelMismatchBanner(sessionModel: session.modelId)
                }

                MetricsBannerView(
                    tps: currentTPS,
                    ttft: currentTTFT,
                    tokenCount: generatedTokenCount,
                    modelName: environment.activeModel
                )

                messagesScrollView
                if !chatToolEntries.isEmpty {
                    mcpToolEntriesStrip
                }
                if let approval = pendingMCPApproval {
                    mcpApprovalCard(approval)
                }
                if editingMessage != nil {
                    editingBanner
                }
                if !pendingImages.isEmpty || !pendingTextFiles.isEmpty {
                    pendingAttachmentsStrip
                }
                Divider()
                chatInputBar
            }
            .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
                handleDropProviders(providers)
            }
        }
        .task {
            loadSavedChatDefaults()
            await reloadSessions()
            await environment.refreshModels()
            await environment.refreshVolumes()
            await environment.refreshMCPState()
            await environment.refreshKnowledgeCollections()
        }
        .sheet(isPresented: $showFullModelConfigSheet) {
            if let activeId = environment.activeModel ?? (selectedModelId.isEmpty ? nil : selectedModelId),
               let record = environment.registeredModels.first(where: { $0.id == activeId }) {
                ModelConfigurationSheet(environment: environment, model: record)
            }
        }
    }

    // MARK: - Sidebar View
    private var chatHistorySidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "chat.history.title"))
                    .font(.headline)
                Spacer()
                Button {
                    startNewChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.body)
                }
                .buttonStyle(.plain)
                .help(String(localized: "chat.history.new"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            if sessions.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "chat.history.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(sessions) { session in
                            chatSessionRow(session)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private func chatSessionRow(_ session: ChatSessionRecord) -> some View {
        let isSelected = session.id == activeSessionId

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if renamingSessionId == session.id {
                    TextField("", text: $renamingTitle, onCommit: {
                        finishRenaming(session)
                    })
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                } else {
                    Text(session.title)
                        .font(.subheadline)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? .primary : .secondary)

                    HStack(spacing: 6) {
                        Text(session.updatedAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.tertiary)

                        if !session.modelId.isEmpty {
                            Text(session.modelId.components(separatedBy: "/").last ?? session.modelId)
                                .font(.caption2)
                                .lineLimit(1)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Spacer()

            Menu {
                Button {
                    renamingSessionId = session.id
                    renamingTitle = session.title
                } label: {
                    Label(String(localized: "chat.history.rename"), systemImage: "pencil")
                }

                Button(role: .destructive) {
                    deleteSession(session)
                } label: {
                    Label(String(localized: "chat.history.delete"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            selectSession(session)
        }
    }

    // MARK: - Top Navigation Bar
    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showHistorySidebar.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
            .help(String(localized: "chat.history.toggle"))

            Text(String(localized: "chat.model.label"))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Picker("", selection: Binding(
                get: {
                    if isLoadingModel {
                        return selectedModelId
                    }
                    return environment.activeModel ?? selectedModelId
                },
                set: { newModel in
                    guard !newModel.isEmpty else { return }
                    selectedModelId = newModel
                    isLoadingModel = true
                    loadErrorMessage = nil
                    Task {
                        do {
                            try await environment.loadModel(modelId: newModel)
                            let profile = environment.profileForModel(newModel)
                            await MainActor.run {
                                self.temperature = profile.temperature
                                self.topP = profile.topP
                                self.maxTokens = profile.maxTokens
                            }
                            if let sId = activeSessionId {
                                try? await environment.chatRepository.updateSessionModel(id: sId, modelId: newModel)
                                await reloadSessions()
                            }
                        } catch {
                            await MainActor.run {
                                self.loadErrorMessage = error.localizedDescription
                            }
                        }
                        await MainActor.run {
                            self.isLoadingModel = false
                        }
                    }
                }
            )) {
                Text(String(localized: "chat.select_model")).tag("")
                ForEach(environment.registeredModels) { model in
                    let available = environment.isModelAvailable(model)
                    Text(available ? model.id : "\(model.id) (\(String(localized: "models.status.disconnected")))")
                        .tag(model.id)
                }
            }
            .disabled(isLoadingModel)
            .frame(maxWidth: 300)

            if isLoadingModel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "chat.loading_model"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let _ = environment.activeModel {
                Button(role: .destructive) {
                    Task {
                        try? await environment.unloadModel()
                        selectedModelId = ""
                    }
                } label: {
                    Label(String(localized: "models.btn.unload"), systemImage: "eject.fill")
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            Menu {
                Button {
                    pinnedCollectionId = nil
                } label: {
                    if pinnedCollectionId == nil {
                        Label(String(localized: "chat.rag.none"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "chat.rag.none"))
                    }
                }
                if !environment.knowledgeCollections.isEmpty {
                    Divider()
                    ForEach(environment.knowledgeCollections) { col in
                        Button {
                            pinnedCollectionId = col.id
                        } label: {
                            if pinnedCollectionId == col.id {
                                Label(col.name, systemImage: "checkmark")
                            } else {
                                Text(col.name)
                            }
                        }
                    }
                }
            } label: {
                let pinnedName = environment.knowledgeCollections.first(where: { $0.id == pinnedCollectionId })?.name
                Label(
                    pinnedName ?? String(localized: "chat.rag.pin"),
                    systemImage: pinnedName != nil ? "books.vertical.fill" : "books.vertical"
                )
            }
            .buttonStyle(.bordered)

            Button {
                showMCPPopover.toggle()
            } label: {
                Label(
                    environment.mcpTools.isEmpty
                        ? String(localized: "chat.mcp.btn")
                        : String(format: String(localized: "chat.mcp.btn_count"), environment.mcpTools.count),
                    systemImage: "wrench.and.screwdriver"
                )
            }
            .buttonStyle(.bordered)
            .popover(isPresented: $showMCPPopover) {
                mcpPopoverContent
            }

            Button {
                showParametersSheet.toggle()
            } label: {
                Label(String(localized: "chat.params.btn"), systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .popover(isPresented: $showParametersSheet) {
                parametersPopoverContent
            }

            Menu {
                Button(String(localized: "chat.export.markdown")) {
                    exportCurrentChat(asJSON: false)
                }
                Button(String(localized: "chat.export.json")) {
                    exportCurrentChat(asJSON: true)
                }
            } label: {
                Label(String(localized: "benchmark.btn.export"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .disabled(messages.isEmpty)

            Button {
                clearCurrentChat()
            } label: {
                Label(String(localized: "chat.clear"), systemImage: "trash")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Parameters Popover
    private var parametersPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "chat.params.title"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(String(localized: "chat.params.temperature"))
                    Spacer()
                    Text(String(format: "%.2f", temperature))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(value: Binding(
                    get: { temperature },
                    set: { newVal in
                        temperature = newVal
                        syncSessionParameters()
                    }
                ), in: 0.0...1.5, step: 0.05)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(String(localized: "chat.params.top_p"))
                    Spacer()
                    Text(String(format: "%.2f", topP))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(value: Binding(
                    get: { topP },
                    set: { newVal in
                        topP = newVal
                        syncSessionParameters()
                    }
                ), in: 0.1...1.0, step: 0.05)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(String(localized: "chat.params.max_tokens"))
                    Spacer()
                    Text("\(maxTokens)")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(value: Binding(
                    get: { Double(maxTokens) },
                    set: { newVal in
                        maxTokens = Int(newVal)
                        syncSessionParameters()
                    }
                ), in: 256...8192, step: 256)
            }

            Divider()

            HStack {
                Text(String(localized: "chat.params.context_length"))
                    .font(.subheadline)
                Spacer()
                Text("\(environment.selectedContextLength / 1024)k")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.tint)
            }

            HStack {
                Button {
                    saveChatDefaults()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: defaultsSavedFeedback ? "checkmark" : "square.and.arrow.down")
                        Text(defaultsSavedFeedback ? String(localized: "chat.params.defaults_saved") : String(localized: "chat.params.save_defaults"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let activeId = environment.activeModel ?? (selectedModelId.isEmpty ? nil : selectedModelId),
                   environment.registeredModels.contains(where: { $0.id == activeId }) {
                    Button {
                        showParametersSheet = false
                        showFullModelConfigSheet = true
                    } label: {
                        Label(String(localized: "models.btn.configure"), systemImage: "gearshape.2")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding()
        .frame(width: 290)
    }

    // MARK: - Messages Scroll View
    private var messagesScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if messages.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 40))
                                .foregroundStyle(.secondary)
                            Text(environment.activeModel == nil ? String(localized: "chat.nomodel") : "Ask anything to begin.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        ForEach(messages) { message in
                            MessageBubbleView(
                                message: message,
                                canMutate: !isGenerating,
                                onEditUserMessage: { item in
                                    beginEditingUserMessage(item)
                                },
                                onRegenerateAssistantMessage: { item in
                                    regenerateAssistantMessage(item)
                                },
                                onSpeakAssistantMessage: { item in
                                    speakAssistantMessage(item)
                                }
                            )
                            .id(message.id)
                        }
                    }
                }
                .padding(16)
            }
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last {
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Input Bar
    private var editingBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil")
                .foregroundStyle(.orange)
            Text(String(localized: "chat.editing.banner"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(String(localized: "general.cancel")) {
                editingMessage = nil
                inputText = ""
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }

    private var pendingAttachmentsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingImages.enumerated()), id: \.offset) { idx, attachment in
                    ZStack(alignment: .topTrailing) {
                        if let data = attachment.decodedData(), let nsImg = NSImage(data: data) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Button {
                            pendingImages.remove(at: idx)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.white, .black.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                    }
                }

                ForEach(pendingTextFiles) { file in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.caption)
                        Text(file.name)
                            .font(.caption)
                            .lineLimit(1)
                        Button {
                            pendingTextFiles.removeAll { $0.id == file.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private var chatInputBar: some View {
        HStack(spacing: 10) {
            Button {
                chooseImageAttachments()
            } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.body)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chat.attach.image"))
            .disabled(isGenerating || pendingImages.count >= ImageAttachment.maxImageCount)

            Button {
                chooseTextFileAttachments()
            } label: {
                Image(systemName: "paperclip")
                    .font(.body)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "chat.attach.file"))
            .disabled(isGenerating)

            Button {
                toggleMicrophoneRecording()
            } label: {
                if isTranscribingAudio {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: isRecordingAudio ? "stop.circle.fill" : "mic")
                        .font(.body)
                        .foregroundStyle(isRecordingAudio ? Color.red : Color.primary)
                }
            }
            .buttonStyle(.borderless)
            .help(String(localized: isRecordingAudio ? "chat.audio.stop_mic" : "chat.audio.start_mic"))
            .disabled(isGenerating || isTranscribingAudio)

            TextField(String(localized: "chat.placeholder"), text: $inputText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .onSubmit {
                    if !NSEvent.modifierFlags.contains(.shift) {
                        sendMessage()
                    }
                }

            if isGenerating {
                Button(role: .destructive) {
                    stopGeneration()
                } label: {
                    Label(String(localized: "chat.stop"), systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    sendMessage()
                } label: {
                    Label(String(localized: "chat.send"), systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    (inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty && pendingTextFiles.isEmpty)
                        || environment.activeModel == nil
                )
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func errorMessageBanner(_ errorMsg: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(errorMsg)
                .font(.caption)
                .foregroundStyle(.red)
            Spacer()
            Button {
                loadErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.12))
    }

    private func modelMismatchBanner(sessionModel: String) -> some View {
        HStack {
            Image(systemName: "info.circle")
                .foregroundStyle(.blue)
            Text("\(String(localized: "chat.session.switch_model")): \(sessionModel)")
                .font(.caption)
            Spacer()
            Button(String(localized: "chat.session.switch_model")) {
                Task {
                    do {
                        isLoadingModel = true
                        try await environment.loadModel(modelId: sessionModel)
                        selectedModelId = sessionModel
                    } catch {
                        loadErrorMessage = error.localizedDescription
                    }
                    isLoadingModel = false
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.08))
    }

    // MARK: - Actions & Persistence
    private func loadSavedChatDefaults() {
        let savedTemp = UserDefaults.standard.double(forKey: "chatDefaultTemperature")
        if savedTemp > 0 { self.temperature = savedTemp }

        let savedTopP = UserDefaults.standard.double(forKey: "chatDefaultTopP")
        if savedTopP > 0 { self.topP = savedTopP }

        let savedMaxTokens = UserDefaults.standard.integer(forKey: "chatDefaultMaxTokens")
        if savedMaxTokens > 0 { self.maxTokens = savedMaxTokens }

        if let savedModel = UserDefaults.standard.string(forKey: "chatDefaultModel"), !savedModel.isEmpty {
            self.selectedModelId = savedModel
        }
    }

    private func saveChatDefaults() {
        UserDefaults.standard.set(temperature, forKey: "chatDefaultTemperature")
        UserDefaults.standard.set(topP, forKey: "chatDefaultTopP")
        UserDefaults.standard.set(maxTokens, forKey: "chatDefaultMaxTokens")
        if !selectedModelId.isEmpty {
            UserDefaults.standard.set(selectedModelId, forKey: "chatDefaultModel")
        }
        withAnimation {
            defaultsSavedFeedback = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                defaultsSavedFeedback = false
            }
        }
    }

    private func syncSessionParameters() {
        guard let sId = activeSessionId else { return }
        Task {
            try? await environment.chatRepository.updateSessionParameters(
                id: sId,
                temperature: temperature,
                topP: topP,
                maxTokens: maxTokens
            )
        }
    }

    private func reloadSessions() async {
        let list = (try? await environment.chatRepository.getAllSessions()) ?? []
        await MainActor.run {
            self.sessions = list
        }
    }

    private func startNewChat() {
        if isGenerating {
            stopGeneration()
        }
        resolvePendingApproval(.deny)
        sessionApprovedMCPTools.removeAll()
        chatToolEntries.removeAll()
        activeSessionId = nil
        messages.removeAll()
        loadSavedChatDefaults()
    }

    private func selectSession(_ session: ChatSessionRecord) {
        if activeSessionId == session.id { return }
        if isGenerating {
            stopGeneration()
        }
        resolvePendingApproval(.deny)
        sessionApprovedMCPTools.removeAll()
        chatToolEntries.removeAll()

        activeSessionId = session.id
        temperature = session.temperature
        topP = session.topP
        maxTokens = session.maxTokens
        if !session.modelId.isEmpty {
            selectedModelId = session.modelId
        }

        Task {
            let records = (try? await environment.chatRepository.getMessages(forSessionId: session.id)) ?? []
            await MainActor.run {
                self.messages = records.map { rec in
                    let role: ChatRole = rec.role == "user" ? .user : (rec.role == "system" ? .system : .assistant)
                    return ChatMessageItem(
                        id: UUID(uuidString: rec.id) ?? UUID(),
                        role: role,
                        content: rec.content,
                        timestamp: rec.createdAt
                    )
                }
            }
        }
    }

    private func deleteSession(_ session: ChatSessionRecord) {
        Task {
            try? await environment.chatRepository.deleteSession(id: session.id)
            await reloadSessions()
            if activeSessionId == session.id {
                await MainActor.run {
                    startNewChat()
                }
            }
        }
    }

    private func finishRenaming(_ session: ChatSessionRecord) {
        let trimmed = renamingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            Task {
                try? await environment.chatRepository.updateSessionTitle(id: session.id, title: trimmed)
                await reloadSessions()
            }
        }
        renamingSessionId = nil
    }

    private func clearCurrentChat() {
        if let sId = activeSessionId {
            Task {
                try? await environment.chatRepository.clearMessages(forSessionId: sId)
            }
        }
        messages.removeAll()
    }

    private func sendMessage() {
        let trimmedText = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmedText.isEmpty || !pendingImages.isEmpty || !pendingTextFiles.isEmpty), environment.activeModel != nil else { return }

        var bodyParts: [String] = []
        if !trimmedText.isEmpty {
            bodyParts.append(trimmedText)
        }
        for file in pendingTextFiles {
            bodyParts.append(file.formattedPromptBlock())
        }
        let text = bodyParts.isEmpty ? "Describe the attached image." : bodyParts.joined(separator: "\n\n")
        let attachedImages = pendingImages
        let editedOrigin = editingMessage

        editingMessage = nil
        inputText = ""
        pendingImages = []
        pendingTextFiles = []

        if let origin = editedOrigin, let idx = messages.firstIndex(where: { $0.id == origin.id }) {
            messages.removeSubrange(idx..<messages.count)
        }

        let userMsg = ChatMessageItem(role: .user, content: text, images: attachedImages)
        messages.append(userMsg)

        runGeneration(promptText: text, persistUserMessage: userMsg, truncateDBFromMessageId: editedOrigin?.id)
    }

    private func beginEditingUserMessage(_ item: ChatMessageItem) {
        guard !isGenerating, item.role == .user else { return }
        editingMessage = item
        inputText = item.content
    }

    private func regenerateAssistantMessage(_ item: ChatMessageItem) {
        guard !isGenerating, item.role == .assistant else { return }
        guard let idx = messages.firstIndex(where: { $0.id == item.id }) else { return }
        messages.removeSubrange(idx..<messages.count)
        let lastUserPrompt = messages.last(where: { $0.role == .user })?.content ?? ""
        guard !lastUserPrompt.isEmpty, environment.activeModel != nil else { return }

        runGeneration(promptText: lastUserPrompt, persistUserMessage: nil, truncateDBFromMessageId: item.id)
    }

    private func toggleMicrophoneRecording() {
        if isRecordingAudio {
            stopRecordingAndTranscribe()
        } else {
            startMicrophoneRecording()
        }
    }

    private func startMicrophoneRecording() {
        loadErrorMessage = nil
        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            loadErrorMessage = String(localized: "chat.audio.no_mic")
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
        let tempURL = tempDir.appendingPathComponent("mlx_mic_\(UUID().uuidString).wav")
        do {
            let file = try AVAudioFile(forWriting: tempURL, settings: format.settings)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                try? file.write(from: buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            self.audioRecorderEngine = audioEngine
            self.recordedAudioFile = file
            self.recordedAudioURL = tempURL
            self.isRecordingAudio = true
        } catch {
            loadErrorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 300)
        }
    }

    private func stopRecordingAndTranscribe() {
        guard let engine = audioRecorderEngine, let fileURL = recordedAudioURL else {
            isRecordingAudio = false
            return
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioRecorderEngine = nil
        recordedAudioFile = nil
        isRecordingAudio = false
        isTranscribingAudio = true

        Task {
            defer { try? FileManager.default.removeItem(at: fileURL) }
            do {
                let data = try Data(contentsOf: fileURL)
                let result = try await environment.audioEngine.transcribe(
                    audioData: data,
                    filename: fileURL.lastPathComponent,
                    model: "mlx-community/whisper-large-v3-turbo",
                    language: nil,
                    responseFormat: "json"
                )
                await MainActor.run {
                    let existing = self.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let addition = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !addition.isEmpty {
                        self.inputText = existing.isEmpty ? addition : "\(existing) \(addition)"
                    }
                    self.isTranscribingAudio = false
                }
            } catch {
                await MainActor.run {
                    self.loadErrorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 320)
                    self.isTranscribingAudio = false
                }
            }
        }
    }

    private func speakAssistantMessage(_ message: ChatMessageItem) {
        guard !isSynthesizingSpeech else { return }
        let cleanText = ParsedMessageContent.parse(message.content).response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return }
        isSynthesizingSpeech = true
        loadErrorMessage = nil

        Task {
            do {
                let speech = try await environment.audioEngine.synthesizeSpeech(
                    model: "mlx-community/Kokoro-82M-bf16",
                    input: String(cleanText.prefix(2000)),
                    voice: "af_heart",
                    responseFormat: "wav",
                    speed: 1.0
                )
                await MainActor.run {
                    do {
                        let player = try AVAudioPlayer(data: speech.audioData)
                        player.prepareToPlay()
                        player.play()
                        self.audioPlayer = player
                    } catch {
                        self.loadErrorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 300)
                    }
                    self.isSynthesizingSpeech = false
                }
            } catch {
                await MainActor.run {
                    self.loadErrorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 320)
                    self.isSynthesizingSpeech = false
                }
            }
        }
    }

    private func runGeneration(
        promptText: String,
        persistUserMessage: ChatMessageItem?,
        truncateDBFromMessageId: UUID?
    ) {
        let assistantMsgId = UUID()
        let assistantMsg = ChatMessageItem(id: assistantMsgId, role: .assistant, content: "")
        messages.append(assistantMsg)

        isGenerating = true
        currentTPS = 0.0
        currentTTFT = nil
        generatedTokenCount = 0

        let startTime = CFAbsoluteTimeGetCurrent()
        var firstTokenTime: CFAbsoluteTime? = nil
        var firstTokenReceived = false

        let currentModel = environment.activeModel ?? selectedModelId
        let modelProfile = environment.profileForModel(currentModel)

        var canonicalMessages = messages.dropLast().compactMap { item -> CanonicalChatMessage? in
            guard !item.content.isEmpty || !item.images.isEmpty else { return nil }
            return CanonicalChatMessage(
                role: item.role.rawValue,
                content: item.content,
                images: item.images.isEmpty ? nil : item.images
            )
        }
        let trimmedSystem = modelProfile.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty && !canonicalMessages.contains(where: { $0.role == "system" }) {
            canonicalMessages.insert(CanonicalChatMessage(role: "system", content: trimmedSystem), at: 0)
        }

        generationTask = Task {
            var targetSessionId = activeSessionId

            if let ragCollectionId = pinnedCollectionId,
               let hits = try? await environment.daemon.knowledgeBaseService.query(
                   collectionId: ragCollectionId,
                   query: promptText,
                   topK: 4
               ),
               !hits.isEmpty {
                let citations = hits.map { hit in
                    ChatCitation(
                        id: hit.chunkId,
                        documentName: hit.filename,
                        heading: hit.heading,
                        snippet: hit.snippet,
                        score: hit.rrfScore
                    )
                }
                let contextLines = hits.enumerated().map { (idx, hit) -> String in
                    let headingSuffix = hit.heading.map { " (\($0))" } ?? ""
                    return "[\(idx + 1)] \(hit.filename)\(headingSuffix):\n\(hit.content)"
                }.joined(separator: "\n\n")
                let ragBlock = "[Knowledge Base Context]\nUse the following local reference excerpts to ground your answer and cite the source filenames when relevant.\n\n\(contextLines)\n\n[End Knowledge Base Context]"
                if let lastUserIdx = canonicalMessages.lastIndex(where: { $0.role == "user" }) {
                    let original = canonicalMessages[lastUserIdx]
                    canonicalMessages[lastUserIdx] = CanonicalChatMessage(
                        role: original.role,
                        content: "\(ragBlock)\n\n\(original.content ?? "")",
                        images: original.images
                    )
                }
                await MainActor.run {
                    if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgId }) {
                        self.messages[idx].citations = citations
                    }
                }
            }

            if !environment.privacyModeEnabled {
                if let truncateId = truncateDBFromMessageId, let sId = targetSessionId {
                    try? await environment.chatRepository.deleteMessagesAfter(
                        sessionId: sId,
                        messageId: truncateId.uuidString,
                        inclusive: true
                    )
                }

                // Auto-create session if this is the start of a conversation
                if targetSessionId == nil {
                    let title = String(promptText.prefix(36)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let newSession = ChatSessionRecord(
                        title: title.isEmpty ? String(localized: "chat.history.untitled") : title,
                        modelId: currentModel,
                        temperature: temperature,
                        topP: topP,
                        maxTokens: maxTokens
                    )
                    try? await environment.chatRepository.saveSession(newSession)
                    targetSessionId = newSession.id
                    await MainActor.run {
                        self.activeSessionId = newSession.id
                    }
                    await reloadSessions()
                }

                if let userMsg = persistUserMessage, let sId = targetSessionId {
                    let userRec = ChatMessageRecord(
                        id: userMsg.id.uuidString,
                        sessionId: sId,
                        role: userMsg.role.rawValue,
                        content: userMsg.content,
                        createdAt: userMsg.timestamp
                    )
                    try? await environment.chatRepository.saveMessage(userRec)
                }
            }

            let activeMCPTools = await environment.mcpClientManager.canonicalToolDefinitions()
            let availableMCPDescriptors = await environment.mcpClientManager.availableTools()
            let toolBridge = ToolBridgeCoordinator()
            let maxToolTurns = 8
            var currentTurn = 0
            var totalDecodedChunks = 0

            var acquiredTicket: InferenceRequestQueue.Ticket?
            var didBeginInference = false

            do {
                let ticket = try await environment.requestQueue.acquire()
                acquiredTicket = ticket

                if await environment.daemon.lifecycleManager.currentModelId != currentModel {
                    try await environment.loadModel(modelId: currentModel)
                }

                try await environment.daemon.lifecycleManager.beginInference()
                didBeginInference = true

                var params = GenerationParameters(
                    profile: modelProfile,
                    fallbackContextLength: environment.selectedContextLength
                )
                params.temperature = Float(temperature)
                params.topP = Float(topP)
                params.maxTokens = maxTokens
                params = params.sanitized()

                while currentTurn < maxToolTurns {
                    try Task.checkCancellation()
                    currentTurn += 1

                    let prepared: PreparedToolBridge?
                    let stream: AsyncThrowingStream<GenerationToken, Error>
                    let parser: ToolCallStreamParser?

                    if !activeMCPTools.isEmpty {
                        let prep = await toolBridge.prepare(
                            messages: canonicalMessages,
                            tools: activeMCPTools,
                            toolChoice: .auto,
                            targetModelId: currentModel,
                            storagePoolManager: environment.storageManager
                        )
                        prepared = prep
                        parser = prep.makeStreamParser()
                        stream = environment.engine.generate(
                            prompt: prep.fallbackPrompt,
                            messages: prep.ipcMessages,
                            tools: prep.nativeTools,
                            parameters: params
                        )
                    } else {
                        prepared = nil
                        parser = nil
                        let ipcMessages = canonicalMessages.map { msg in
                            IPCMessage(
                                role: msg.role,
                                content: msg.content ?? "",
                                name: msg.name,
                                toolCallId: msg.toolCallId,
                                images: msg.images
                            )
                        }
                        stream = environment.engine.generate(
                            prompt: promptText,
                            messages: ipcMessages,
                            parameters: params
                        )
                    }

                    var pendingTextBuffer = ""
                    var turnAssistantText = ""
                    var turnToolCalls: [CanonicalToolCall] = []
                    var lastUIFlushTime = CFAbsoluteTimeGetCurrent()

                    for try await token in stream {
                        try Task.checkCancellation()
                        let now = CFAbsoluteTimeGetCurrent()
                        if !firstTokenReceived && (!token.text.isEmpty || token.isFirstToken) {
                            firstTokenReceived = true
                            firstTokenTime = now
                            let ttft = token.ttftMs ?? ((now - startTime) * 1000.0)
                            await MainActor.run {
                                self.currentTTFT = ttft
                                self.environment.lastTTFT = ttft
                            }
                        }

                        if !token.text.isEmpty {
                            totalDecodedChunks += 1
                            if let parser {
                                let events = parser.processChunk(token.text)
                                for event in events {
                                    switch event {
                                    case .text(let chunk):
                                        pendingTextBuffer += chunk
                                        turnAssistantText += chunk
                                    case .reasoning(let thought):
                                        pendingTextBuffer += thought
                                    case .toolCall(let call, _):
                                        turnToolCalls.append(call)
                                    }
                                }
                            } else {
                                pendingTextBuffer += token.text
                                turnAssistantText += token.text
                            }
                        }

                        let shouldFlush = token.isFinished || totalDecodedChunks == 1 || (now - lastUIFlushTime) >= 0.032
                        if shouldFlush {
                            let flushedText = pendingTextBuffer
                            pendingTextBuffer = ""
                            lastUIFlushTime = now

                            let computedDecodeTps: Double = {
                                if let engineTps = token.generationTps, engineTps > 0 {
                                    return engineTps
                                }
                                if let first = firstTokenTime, totalDecodedChunks > 1 {
                                    let decodeElapsed = max(0.001, now - first)
                                    return Double(totalDecodedChunks - 1) / decodeElapsed
                                }
                                return token.tps ?? 0.0
                            }()

                            let totalTokensDisplay = token.completionTokens ?? totalDecodedChunks
                            await MainActor.run {
                                if !flushedText.isEmpty,
                                   let idx = self.messages.firstIndex(where: { $0.id == assistantMsgId }) {
                                    self.messages[idx].content += flushedText
                                }
                                self.generatedTokenCount = totalTokensDisplay
                                if computedDecodeTps > 0 {
                                    self.currentTPS = computedDecodeTps
                                    self.environment.liveGenerationTPS = computedDecodeTps
                                    self.environment.tpsHistory.append(computedDecodeTps)
                                }
                            }
                        }
                    }

                    if let parser {
                        for event in parser.finish() {
                            switch event {
                            case .text(let chunk):
                                pendingTextBuffer += chunk
                                turnAssistantText += chunk
                            case .reasoning(let thought):
                                pendingTextBuffer += thought
                            case .toolCall(let call, _):
                                turnToolCalls.append(call)
                            }
                        }
                    }

                    if !pendingTextBuffer.isEmpty {
                        let tail = pendingTextBuffer
                        await MainActor.run {
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgId }) {
                                self.messages[idx].content += tail
                            }
                        }
                    }

                    guard prepared != nil, !turnToolCalls.isEmpty else {
                        break
                    }

                    canonicalMessages.append(
                        CanonicalChatMessage(
                            role: "assistant",
                            content: turnAssistantText.isEmpty ? nil : turnAssistantText,
                            toolCalls: turnToolCalls
                        )
                    )

                    for call in turnToolCalls {
                        try Task.checkCancellation()
                        let descriptor = availableMCPDescriptors.first(where: { $0.namespacedName == call.name })
                        let serverName = descriptor?.serverName ?? "mcp"
                        let originalName = descriptor?.originalName ?? call.name
                        let redactedArgs = SecretRedactor.redact(call.argumentsJSON, maxLength: 2048)

                        let entryId = UUID()
                        await MainActor.run {
                            self.chatToolEntries.append(
                                ChatToolCallEntry(
                                    id: entryId,
                                    toolName: originalName,
                                    serverName: serverName,
                                    argumentsJSON: redactedArgs,
                                    status: "pending"
                                )
                            )
                        }

                        let alreadyApproved = await MainActor.run {
                            self.sessionApprovedMCPTools.contains(call.name)
                        }

                        let decision: MCPApprovalDecision
                        if alreadyApproved {
                            decision = .allowInSession
                        } else {
                            decision = await requestMCPApproval(
                                toolCall: call,
                                serverName: serverName,
                                originalToolName: originalName,
                                argumentsPreview: redactedArgs
                            )
                        }

                        if decision == .deny {
                            await MainActor.run {
                                if let idx = self.chatToolEntries.firstIndex(where: { $0.id == entryId }) {
                                    self.chatToolEntries[idx].status = "denied"
                                    self.chatToolEntries[idx].isError = true
                                    self.chatToolEntries[idx].resultText = "Denied by user"
                                }
                            }
                            canonicalMessages.append(
                                CanonicalChatMessage(
                                    role: "tool",
                                    content: "Tool call was denied by the user.",
                                    name: call.name,
                                    toolCallId: call.id
                                )
                            )
                            continue
                        }

                        if decision == .allowInSession {
                            await MainActor.run {
                                _ = self.sessionApprovedMCPTools.insert(call.name)
                            }
                        }

                        await MainActor.run {
                            if let idx = self.chatToolEntries.firstIndex(where: { $0.id == entryId }) {
                                self.chatToolEntries[idx].status = "approved"
                            }
                        }

                        do {
                            let result = try await environment.mcpClientManager.callTool(
                                namespacedName: call.name,
                                arguments: call.resolvedArgumentsObject()
                            )
                            let safeResult = SecretRedactor.redact(result.contentText, maxLength: 4096)
                            await MainActor.run {
                                if let idx = self.chatToolEntries.firstIndex(where: { $0.id == entryId }) {
                                    self.chatToolEntries[idx].status = result.isError ? "failed" : "completed"
                                    self.chatToolEntries[idx].isError = result.isError
                                    self.chatToolEntries[idx].resultText = safeResult
                                }
                            }
                            canonicalMessages.append(
                                CanonicalChatMessage(
                                    role: "tool",
                                    content: result.contentText,
                                    name: call.name,
                                    toolCallId: call.id
                                )
                            )
                        } catch {
                            let safeErr = SecretRedactor.redact(error.localizedDescription, maxLength: 1024)
                            await MainActor.run {
                                if let idx = self.chatToolEntries.firstIndex(where: { $0.id == entryId }) {
                                    self.chatToolEntries[idx].status = "failed"
                                    self.chatToolEntries[idx].isError = true
                                    self.chatToolEntries[idx].resultText = safeErr
                                }
                            }
                            canonicalMessages.append(
                                CanonicalChatMessage(
                                    role: "tool",
                                    content: "Tool execution error: \(safeErr)",
                                    name: call.name,
                                    toolCallId: call.id
                                )
                            )
                        }
                    }
                }

                if didBeginInference {
                    await environment.daemon.lifecycleManager.finishInference()
                    await environment.daemon.lifecycleManager.touchActive()
                }
                await environment.requestQueue.release(ticket)
            } catch {
                if didBeginInference {
                    await environment.daemon.lifecycleManager.finishInference()
                    await environment.daemon.lifecycleManager.touchActive()
                }
                if let ticket = acquiredTicket {
                    await environment.requestQueue.release(ticket)
                }
                if !(error is CancellationError) {
                    await MainActor.run {
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgId }) {
                            self.messages[idx].content += "\n[Error: \(SecretRedactor.redact(error.localizedDescription))]"
                        }
                    }
                }
            }

            // Persist the completed assistant message unless privacy mode is enabled
            if !environment.privacyModeEnabled, let sId = targetSessionId {
                let finalContent = await MainActor.run {
                    self.messages.first(where: { $0.id == assistantMsgId })?.content ?? ""
                }
                let assistantRec = ChatMessageRecord(
                    id: assistantMsgId.uuidString,
                    sessionId: sId,
                    role: "assistant",
                    content: finalContent,
                    createdAt: Date()
                )
                try? await environment.chatRepository.saveMessage(assistantRec)
                await reloadSessions()
            }

            await MainActor.run {
                self.isGenerating = false
                self.environment.liveGenerationTPS = 0.0
            }
        }
    }

    private func stopGeneration() {
        resolvePendingApproval(.deny)
        generationTask?.cancel()
        generationTask = nil
        Task {
            await environment.engine.abortGeneration()
        }
        isGenerating = false
        environment.liveGenerationTPS = 0.0
    }

    @MainActor
    private func requestMCPApproval(
        toolCall: CanonicalToolCall,
        serverName: String,
        originalToolName: String,
        argumentsPreview: String
    ) async -> MCPApprovalDecision {
        resolvePendingApproval(.deny)
        return await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
            self.pendingMCPApproval = MCPPendingToolApproval(
                toolCall: toolCall,
                serverName: serverName,
                originalToolName: originalToolName,
                argumentsPreview: argumentsPreview
            )
        }
    }

    private func resolvePendingApproval(_ decision: MCPApprovalDecision) {
        if let cont = approvalContinuation {
            approvalContinuation = nil
            pendingMCPApproval = nil
            cont.resume(returning: decision)
        } else {
            pendingMCPApproval = nil
        }
    }

    private var mcpPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "chat.mcp.title"))
                .font(.headline)

            if environment.mcpServers.isEmpty {
                Text(String(localized: "chat.mcp.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(environment.mcpServers) { server in
                    let status = environment.mcpStatuses[server.id] ?? .disconnected
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name)
                                .font(.subheadline.weight(.medium))
                            Text(mcpStatusLabel(status))
                                .font(.caption2)
                                .foregroundStyle(mcpStatusColor(status))
                        }
                        Spacer()
                        if case .connected = status {
                            Button(String(localized: "chat.mcp.disconnect")) {
                                Task { await environment.disconnectMCPServer(id: server.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        } else {
                            Button(String(localized: "chat.mcp.connect")) {
                                mcpStatusError = nil
                                Task {
                                    do {
                                        try await environment.connectMCPServer(id: server.id)
                                    } catch {
                                        await MainActor.run {
                                            mcpStatusError = SecretRedactor.redact(error.localizedDescription)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        Button(role: .destructive) {
                            Task { await environment.deleteMCPServer(id: server.id) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            Divider()

            Text(String(localized: "chat.mcp.add_server"))
                .font(.subheadline.weight(.medium))

            TextField(String(localized: "chat.mcp.server_name"), text: $mcpServerNameInput)
                .textFieldStyle(.roundedBorder)

            Picker("", selection: $mcpTransportInput) {
                Text("stdio").tag(MCPTransportType.stdio)
                Text("SSE / HTTP").tag(MCPTransportType.httpSSE)
            }
            .pickerStyle(.segmented)

            if mcpTransportInput == .stdio {
                TextField(String(localized: "chat.mcp.command_placeholder"), text: $mcpCommandInput)
                    .textFieldStyle(.roundedBorder)
                TextField(String(localized: "chat.mcp.args_placeholder"), text: $mcpArgsInput)
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField(String(localized: "chat.mcp.endpoint_placeholder"), text: $mcpEndpointInput)
                    .textFieldStyle(.roundedBorder)
            }

            if let err = mcpStatusError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(String(localized: "settings.security.save_btn")) {
                    addMCPServerFromForm()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(mcpServerNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var mcpToolEntriesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chatToolEntries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: entry.isError ? "xmark.circle.fill" : (entry.status == "completed" ? "checkmark.circle.fill" : "clock"))
                                .foregroundStyle(entry.isError ? .red : (entry.status == "completed" ? .green : .orange))
                                .font(.caption2)
                            Text("\(entry.serverName): \(entry.toolName)")
                                .font(.caption2.weight(.semibold))
                        }
                        if let result = entry.resultText, !result.isEmpty {
                            Text(result)
                                .font(.system(.caption2, design: .monospaced))
                                .lineLimit(2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: 260, alignment: .leading)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private func mcpApprovalCard(_ approval: MCPPendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    String(format: String(localized: "chat.mcp.approval_title"), approval.originalToolName, approval.serverName),
                    systemImage: "exclamationmark.shield"
                )
                .font(.subheadline.weight(.semibold))
                Spacer()
            }
            Text(approval.argumentsPreview)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(6)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 8) {
                Button(String(localized: "chat.mcp.allow_once")) {
                    resolvePendingApproval(.allowOnce)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(String(localized: "chat.mcp.allow_session")) {
                    resolvePendingApproval(.allowInSession)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(String(localized: "chat.mcp.deny"), role: .destructive) {
                    resolvePendingApproval(.deny)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.4), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func addMCPServerFromForm() {
        mcpStatusError = nil
        let args = mcpArgsInput
            .split(separator: " ")
            .map { String($0) }
            .filter { !$0.isEmpty }
        let config = MCPServerConfig(
            name: mcpServerNameInput.trimmingCharacters(in: .whitespacesAndNewlines),
            transport: mcpTransportInput,
            command: mcpTransportInput == .stdio ? mcpCommandInput.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            arguments: mcpTransportInput == .stdio ? args : [],
            endpointURL: mcpTransportInput == .httpSSE ? mcpEndpointInput.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        )
        Task {
            do {
                try await environment.saveMCPServer(config)
                await MainActor.run {
                    mcpServerNameInput = ""
                    mcpCommandInput = ""
                    mcpArgsInput = ""
                    mcpEndpointInput = ""
                }
            } catch {
                await MainActor.run {
                    mcpStatusError = SecretRedactor.redact(error.localizedDescription)
                }
            }
        }
    }

    private func mcpStatusLabel(_ status: MCPServerStatus) -> String {
        switch status {
        case .disconnected: return String(localized: "chat.mcp.status.disconnected")
        case .connecting: return String(localized: "chat.mcp.status.connecting")
        case .connected(let count): return String(format: String(localized: "chat.mcp.status.connected"), count)
        case .error(let msg): return msg
        }
    }

    private func mcpStatusColor(_ status: MCPServerStatus) -> Color {
        switch status {
        case .disconnected: return .secondary
        case .connecting: return .orange
        case .connected: return .green
        case .error: return .red
        }
    }

    private func chooseImageAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif]
        if panel.runModal() == .OK {
            for url in panel.urls {
                addImageAttachment(fromFileURL: url)
            }
        }
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        let imageExts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
                        if imageExts.contains(url.pathExtension.lowercased()) {
                            self.addImageAttachment(fromFileURL: url)
                        } else {
                            self.addTextFileAttachment(fromFileURL: url)
                        }
                    }
                }
                handled = true
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let attachment = try? ImageAttachment.validated(dataURLOrBase64: data.base64EncodedString()) else { return }
                    Task { @MainActor in
                        if self.pendingImages.count < ImageAttachment.maxImageCount {
                            self.pendingImages.append(attachment)
                        }
                    }
                }
                handled = true
            }
        }
        return handled
    }

    private func chooseTextFileAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                addTextFileAttachment(fromFileURL: url)
            }
        }
    }

    private func addTextFileAttachment(fromFileURL url: URL) {
        do {
            let file = try AttachedTextFile.load(from: url)
            if !pendingTextFiles.contains(where: { $0.name == file.name && $0.content == file.content }) {
                pendingTextFiles.append(file)
            }
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }

    private func exportCurrentChat(asJSON: Bool) {
        let title = activeSession?.title ?? "chat-export"
        let modelId = activeSession?.modelId ?? environment.activeModel ?? "mlx-station"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(title).\(asJSON ? "json" : "md")"
        panel.allowedContentTypes = asJSON ? [.json] : [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            if asJSON {
                let data = try ChatExporter.exportJSON(title: title, modelId: modelId, messages: messages)
                try data.write(to: url, options: .atomic)
            } else {
                let md = ChatExporter.exportMarkdown(title: title, modelId: modelId, messages: messages)
                try md.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }

    private func addImageAttachment(fromFileURL url: URL) {
        guard pendingImages.count < ImageAttachment.maxImageCount else { return }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64,
              fileSize > 0,
              fileSize <= ImageAttachment.maxDecodedBytes,
              let data = try? Data(contentsOf: url) else {
            return
        }
        do {
            let attachment = try ImageAttachment.validated(dataURLOrBase64: data.base64EncodedString())
            pendingImages.append(attachment)
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }
}
