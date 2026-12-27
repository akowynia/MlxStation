import SwiftUI
import AppKit
import Carbon
@preconcurrency import ScreenCaptureKit
import CoreGraphics
import MLXCore
import MLXInference

public struct QuickLauncherHotkeyConfig: Codable, Sendable, Equatable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var displayLabel: String

    public init(
        keyCode: UInt32 = 49, // Space
        modifiers: UInt32 = UInt32(cmdKey | shiftKey),
        displayLabel: String = "⌘⇧Space"
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayLabel = displayLabel
    }
}

@MainActor
public final class QuickLauncherController {
    public static let shared = QuickLauncherController()

    private var panel: NSPanel?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private weak var environment: AppEnvironment?
    private var onMoveToFullChat: (() -> Void)?

    private init() {}

    public func configure(environment: AppEnvironment, onMoveToFullChat: @escaping () -> Void) {
        self.environment = environment
        self.onMoveToFullChat = onMoveToFullChat
    }

    public func registerHotkey(config: QuickLauncherHotkeyConfig = QuickLauncherHotkeyConfig()) {
        unregisterHotkey()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, _, _ -> OSStatus in
            Task { @MainActor in
                QuickLauncherController.shared.togglePanel()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x4D4C5853), id: 1) // "MLXS"
        RegisterEventHotKey(
            config.keyCode,
            config.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    public func unregisterHotkey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    public func togglePanel() {
        if let panel, panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    public func showPanel() {
        guard let environment else { return }

        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 340),
                styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .closable],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.titleVisibility = .hidden
            newPanel.titlebarAppearsTransparent = true
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.isMovableByWindowBackground = true

            let rootView = QuickLauncherView(
                environment: environment,
                onDismiss: { [weak self] in self?.hidePanel() },
                onMoveToFullChat: { [weak self] in
                    self?.hidePanel()
                    self?.onMoveToFullChat?()
                }
            )
            newPanel.contentView = NSHostingView(rootView: rootView)
            self.panel = newPanel
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first, let panel {
            let frame = screen.visibleFrame
            let x = frame.midX - panel.frame.width / 2
            let y = frame.midY + frame.height * 0.12 - panel.frame.height / 2
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: false)
    }

    public func hidePanel() {
        panel?.orderOut(nil)
    }
}

public struct QuickLauncherView: View {
    @Bindable var environment: AppEnvironment
    let onDismiss: () -> Void
    let onMoveToFullChat: () -> Void

    @UIState private var promptText: String = ""
    @UIState private var responseText: String = ""
    @UIState private var isGenerating: Bool = false
    @UIState private var capturedAttachment: ImageAttachment? = nil
    @UIState private var errorMessage: String? = nil

    public init(
        environment: AppEnvironment,
        onDismiss: @escaping () -> Void,
        onMoveToFullChat: @escaping () -> Void
    ) {
        self.environment = environment
        self.onDismiss = onDismiss
        self.onMoveToFullChat = onMoveToFullChat
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                TextField(String(localized: "quick_launcher.placeholder"), text: $promptText)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit {
                        runPrompt()
                    }

                Button {
                    captureScreenAndSend()
                } label: {
                    Label(String(localized: "quick_launcher.capture_screen"), systemImage: "camera.viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isGenerating)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            HStack {
                Text(environment.activeModel ?? String(localized: "quick_launcher.no_model"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if capturedAttachment != nil {
                    Label(String(localized: "quick_launcher.screen_attached"), systemImage: "photo")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
                Spacer()
                if isGenerating {
                    ProgressView().controlSize(.small)
                }
            }

            Divider()

            if let err = errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            ScrollView {
                Text(responseText.isEmpty ? String(localized: "quick_launcher.empty_hint") : responseText)
                    .font(.callout)
                    .foregroundStyle(responseText.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160)

            HStack {
                Button {
                    moveToFullChat()
                } label: {
                    Label(String(localized: "quick_launcher.move_to_chat"), systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && responseText.isEmpty)

                Spacer()

                Button {
                    runPrompt()
                } label: {
                    Label(String(localized: "quick_launcher.send"), systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGenerating || (promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && capturedAttachment == nil))
            }
        }
        .padding(16)
        .frame(width: 640, height: 340)
    }

    private func captureScreenAndSend() {
        errorMessage = nil
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    await MainActor.run {
                        self.errorMessage = String(localized: "quick_launcher.no_display")
                    }
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = min(display.width, 1600)
                config.height = min(display.height, 1000)
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let rep = NSBitmapImageRep(cgImage: image)
                guard let pngData = rep.representation(using: .png, properties: [:]) else {
                    await MainActor.run {
                        self.errorMessage = String(localized: "quick_launcher.capture_failed")
                    }
                    return
                }
                let attachment = ImageAttachment(
                    mimeType: "image/png",
                    base64Data: pngData.base64EncodedString()
                )
                await MainActor.run {
                    self.capturedAttachment = attachment
                    if self.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.promptText = "Describe what is shown on this screen."
                    }
                }
                runPrompt()
            } catch {
                await MainActor.run {
                    self.errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 260)
                }
            }
        }
    }

    private func runPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || capturedAttachment != nil else { return }
        guard let activeModel = environment.activeModel else {
            errorMessage = String(localized: "quick_launcher.no_model")
            return
        }

        let effectivePrompt = trimmed.isEmpty ? "Describe this image." : trimmed
        let images = capturedAttachment.map { [$0] }
        let message = IPCMessage(role: "user", content: effectivePrompt, images: images)
        let params = GenerationParameters(temperature: 0.5, topP: 0.9, maxTokens: 512)

        isGenerating = true
        responseText = ""
        errorMessage = nil

        Task {
            do {
                let ticket = try await environment.requestQueue.acquire()
                defer {
                    Task { await environment.requestQueue.release(ticket) }
                }
                try? await environment.daemon.lifecycleManager.beginInference()
                defer {
                    Task { await environment.daemon.lifecycleManager.finishInference() }
                }
                let stream = environment.engine.generate(prompt: effectivePrompt, messages: [message], parameters: params)
                for try await token in stream {
                    await MainActor.run {
                        self.responseText += token.text
                    }
                }
                _ = activeModel
                await MainActor.run {
                    self.isGenerating = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 260)
                    self.isGenerating = false
                }
            }
        }
    }

    private func moveToFullChat() {
        let prompt = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelId = environment.activeModel ?? ""

        Task {
            if !environment.privacyModeEnabled && (!prompt.isEmpty || !reply.isEmpty) {
                let title = String((prompt.isEmpty ? "Quick Launcher" : prompt).prefix(36))
                let session = ChatSessionRecord(title: title, modelId: modelId)
                try? await environment.chatRepository.saveSession(session)
                if !prompt.isEmpty {
                    try? await environment.chatRepository.saveMessage(
                        ChatMessageRecord(sessionId: session.id, role: "user", content: prompt)
                    )
                }
                if !reply.isEmpty {
                    try? await environment.chatRepository.saveMessage(
                        ChatMessageRecord(sessionId: session.id, role: "assistant", content: reply)
                    )
                }
            }
            await MainActor.run {
                onMoveToFullChat()
            }
        }
    }
}
