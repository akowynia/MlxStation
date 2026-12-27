import SwiftUI
import AppKit
import MLXInference

public enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

public struct ChatCitation: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let documentName: String
    public let heading: String?
    public let snippet: String
    public let score: Double

    public init(
        id: String,
        documentName: String,
        heading: String? = nil,
        snippet: String,
        score: Double
    ) {
        self.id = id
        self.documentName = documentName
        self.heading = heading
        self.snippet = snippet
        self.score = score
    }
}

public struct ChatMessageItem: Identifiable, Sendable {
    public let id: UUID
    public let role: ChatRole
    public var content: String
    public var images: [ImageAttachment]
    public var citations: [ChatCitation]
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        images: [ImageAttachment] = [],
        citations: [ChatCitation] = [],
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.images = images
        self.citations = citations
        self.timestamp = timestamp
    }
}

public struct ParsedMessageContent {
    public let thought: String?
    public let response: String
    public let isThinking: Bool

    public static func parse(_ raw: String) -> ParsedMessageContent {
        let gemmaStart = "<|channel>thought"
        let gemmaEnd = "<channel|>"
        let thinkStart = "<think>"
        let thinkEnd = "</think>"

        if let startRange = raw.range(of: gemmaStart) {
            if let endRange = raw.range(of: gemmaEnd, range: startRange.upperBound..<raw.endIndex) {
                let thought = String(raw[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let response = String(raw[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return ParsedMessageContent(thought: thought.isEmpty ? nil : thought, response: response, isThinking: false)
            } else {
                let thought = String(raw[startRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return ParsedMessageContent(thought: thought.isEmpty ? nil : thought, response: "", isThinking: true)
            }
        } else if let startRange = raw.range(of: thinkStart) {
            if let endRange = raw.range(of: thinkEnd, range: startRange.upperBound..<raw.endIndex) {
                let thought = String(raw[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let response = String(raw[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return ParsedMessageContent(thought: thought.isEmpty ? nil : thought, response: response, isThinking: false)
            } else {
                let thought = String(raw[startRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return ParsedMessageContent(thought: thought.isEmpty ? nil : thought, response: "", isThinking: true)
            }
        }

        return ParsedMessageContent(thought: nil, response: raw, isThinking: false)
    }
}

public struct MessageBubbleView: View {
    let message: ChatMessageItem
    var canMutate: Bool = false
    var onEditUserMessage: ((ChatMessageItem) -> Void)? = nil
    var onRegenerateAssistantMessage: ((ChatMessageItem) -> Void)? = nil
    var onSpeakAssistantMessage: ((ChatMessageItem) -> Void)? = nil
    @UIState private var isThoughtExpanded: Bool = false
    @UIState private var isCitationsExpanded: Bool = false

    public init(
        message: ChatMessageItem,
        canMutate: Bool = false,
        onEditUserMessage: ((ChatMessageItem) -> Void)? = nil,
        onRegenerateAssistantMessage: ((ChatMessageItem) -> Void)? = nil,
        onSpeakAssistantMessage: ((ChatMessageItem) -> Void)? = nil
    ) {
        self.message = message
        self.canMutate = canMutate
        self.onEditUserMessage = onEditUserMessage
        self.onRegenerateAssistantMessage = onRegenerateAssistantMessage
        self.onSpeakAssistantMessage = onSpeakAssistantMessage
    }

    private var parsed: ParsedMessageContent {
        ParsedMessageContent.parse(message.content)
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if message.role == .assistant {
                Image(systemName: "cpu")
                    .foregroundStyle(.tint)
                    .frame(width: 28, height: 28)
                    .background(Color.secondary.opacity(0.12), in: Circle())
            } else {
                Spacer(minLength: 40)
            }

            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
                Text(message.role == .user ? String(localized: "chat.role.you") : String(localized: "chat.role.assistant"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if message.role == .assistant {
                    VStack(alignment: .leading, spacing: 8) {
                        if let thought = parsed.thought {
                            DisclosureGroup(
                                isExpanded: $isThoughtExpanded,
                                content: {
                                    Text(thought)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .padding(.top, 4)
                                },
                                label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: parsed.isThinking ? "brain.head.profile" : "checkmark.circle")
                                            .foregroundStyle(parsed.isThinking ? .blue : .secondary)
                                        Text(parsed.isThinking ? String(localized: "chat.thought.thinking") : String(localized: "chat.thought.title"))
                                            .font(.caption)
                                            .fontWeight(.medium)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }

                        if !parsed.response.isEmpty {
                            MarkdownContentView(content: parsed.response)
                        } else if parsed.isThinking {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(String(localized: "chat.thought.generating"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.primary)

                    if !message.citations.isEmpty {
                        DisclosureGroup(
                            isExpanded: $isCitationsExpanded,
                            content: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(message.citations) { citation in
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "doc.text")
                                                    .font(.caption2)
                                                    .foregroundStyle(.tint)
                                                Text(citation.documentName)
                                                    .font(.caption)
                                                    .fontWeight(.semibold)
                                                if let heading = citation.heading, !heading.isEmpty {
                                                    Text("· \(heading)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Text(String(format: "%.3f", citation.score))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.tertiary)
                                            }
                                            Text(citation.snippet)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(3)
                                                .textSelection(.enabled)
                                        }
                                        .padding(6)
                                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                                .padding(.top, 4)
                            },
                            label: {
                                Label(
                                    String(format: String(localized: "chat.citations.count"), message.citations.count),
                                    systemImage: "books.vertical"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 12) {
                        if let onSpeak = onSpeakAssistantMessage, !parsed.response.isEmpty {
                            Button {
                                onSpeak(message)
                            } label: {
                                Label(String(localized: "chat.audio.listen"), systemImage: "speaker.wave.2")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                        if canMutate, let onRegenerate = onRegenerateAssistantMessage {
                            Button {
                                onRegenerate(message)
                            } label: {
                                Label(String(localized: "chat.action.regenerate"), systemImage: "arrow.clockwise")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 6) {
                        if !message.images.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(Array(message.images.enumerated()), id: \.offset) { _, img in
                                    if let data = img.decodedData(), let nsImage = NSImage(data: data) {
                                        Image(nsImage: nsImage)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                        }
                        Text(message.content)
                            .font(.body)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)

                        if canMutate, let onEdit = onEditUserMessage {
                            Button {
                                onEdit(message)
                            } label: {
                                Label(String(localized: "chat.action.edit_resend"), systemImage: "pencil")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if message.role == .user {
                Image(systemName: "person.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.secondary.opacity(0.12), in: Circle())
            } else {
                Spacer(minLength: 40)
            }
        }
    }
}
