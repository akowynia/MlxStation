import SwiftUI
import AppKit

public enum MarkdownBlock: Identifiable, Sendable, Equatable {
    case heading(id: String, level: Int, text: String)
    case codeBlock(id: String, language: String, code: String)
    case blockquote(id: String, text: String)
    case bulletList(id: String, items: [String])
    case numberedList(id: String, items: [(number: Int, text: String)])
    case divider(id: String)
    case paragraph(id: String, text: String)

    public var id: String {
        switch self {
        case .heading(let id, _, _): return id
        case .codeBlock(let id, _, _): return id
        case .blockquote(let id, _): return id
        case .bulletList(let id, _): return id
        case .numberedList(let id, _): return id
        case .divider(let id): return id
        case .paragraph(let id, _): return id
        }
    }

    public static func == (lhs: MarkdownBlock, rhs: MarkdownBlock) -> Bool {
        switch (lhs, rhs) {
        case let (.heading(id1, l1, t1), .heading(id2, l2, t2)):
            return id1 == id2 && l1 == l2 && t1 == t2
        case let (.codeBlock(id1, lang1, c1), .codeBlock(id2, lang2, c2)):
            return id1 == id2 && lang1 == lang2 && c1 == c2
        case let (.blockquote(id1, t1), .blockquote(id2, t2)):
            return id1 == id2 && t1 == t2
        case let (.bulletList(id1, i1), .bulletList(id2, i2)):
            return id1 == id2 && i1 == i2
        case let (.numberedList(id1, i1), .numberedList(id2, i2)):
            return id1 == id2 && i1.map(\.number) == i2.map(\.number) && i1.map(\.text) == i2.map(\.text)
        case let (.divider(id1), .divider(id2)):
            return id1 == id2
        case let (.paragraph(id1, t1), .paragraph(id2, t2)):
            return id1 == id2 && t1 == t2
        default:
            return false
        }
    }
}

public struct MarkdownParser {
    public static func parse(_ raw: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = raw.components(separatedBy: "\n")
        var blockIndex = 0

        var inCodeBlock = false
        var currentCodeLanguage = ""
        var currentCodeLines: [String] = []

        var currentParagraphLines: [String] = []
        var currentBulletItems: [String] = []
        var currentNumberedItems: [(number: Int, text: String)] = []

        func flushParagraph() {
            if !currentParagraphLines.isEmpty {
                let text = currentParagraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    blocks.append(.paragraph(id: "block-\(blockIndex)", text: text))
                    blockIndex += 1
                }
                currentParagraphLines.removeAll()
            }
        }

        func flushBulletList() {
            if !currentBulletItems.isEmpty {
                blocks.append(.bulletList(id: "block-\(blockIndex)", items: currentBulletItems))
                blockIndex += 1
                currentBulletItems.removeAll()
            }
        }

        func flushNumberedList() {
            if !currentNumberedItems.isEmpty {
                blocks.append(.numberedList(id: "block-\(blockIndex)", items: currentNumberedItems))
                blockIndex += 1
                currentNumberedItems.removeAll()
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Code Block Fence check
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    // Close code block
                    let code = currentCodeLines.joined(separator: "\n")
                    blocks.append(.codeBlock(id: "block-\(blockIndex)", language: currentCodeLanguage, code: code))
                    blockIndex += 1
                    currentCodeLines.removeAll()
                    currentCodeLanguage = ""
                    inCodeBlock = false
                } else {
                    // Open code block
                    flushParagraph()
                    flushBulletList()
                    flushNumberedList()

                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    currentCodeLanguage = lang
                    currentCodeLines.removeAll()
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                currentCodeLines.append(line)
                continue
            }

            // 2. Blank line flushes lists and paragraphs
            if trimmed.isEmpty {
                flushParagraph()
                flushBulletList()
                flushNumberedList()
                continue
            }

            // 3. Horizontal Rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                flushBulletList()
                flushNumberedList()
                blocks.append(.divider(id: "block-\(blockIndex)"))
                blockIndex += 1
                continue
            }

            // 4. Headings
            if trimmed.hasPrefix("#") {
                var level = 0
                for ch in trimmed {
                    if ch == "#" {
                        level += 1
                    } else {
                        break
                    }
                }
                if level >= 1 && level <= 6 {
                    let text = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                    flushParagraph()
                    flushBulletList()
                    flushNumberedList()
                    blocks.append(.heading(id: "block-\(blockIndex)", level: level, text: text))
                    blockIndex += 1
                    continue
                }
            }

            // 5. Blockquote
            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushBulletList()
                flushNumberedList()
                let quoteText = String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                blocks.append(.blockquote(id: "block-\(blockIndex)", text: quoteText))
                blockIndex += 1
                continue
            }

            // 6. Bullet List
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                flushNumberedList()
                let itemText = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                currentBulletItems.append(itemText)
                continue
            }

            // 7. Numbered List (e.g. "1. ")
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx < trimmed.index(trimmed.startIndex, offsetBy: min(5, trimmed.count)) {
                let numPrefix = trimmed[..<dotIdx]
                if let num = Int(numPrefix) {
                    let remainder = trimmed[trimmed.index(after: dotIdx)...].trimmingCharacters(in: .whitespaces)
                    flushParagraph()
                    flushBulletList()
                    currentNumberedItems.append((number: num, text: remainder))
                    continue
                }
            }

            // 8. Normal text line - flushes lists if ongoing
            flushBulletList()
            flushNumberedList()
            currentParagraphLines.append(line)
        }

        // Flush remaining buffers
        if inCodeBlock {
            let code = currentCodeLines.joined(separator: "\n")
            blocks.append(.codeBlock(id: "block-\(blockIndex)", language: currentCodeLanguage, code: code))
        } else {
            flushParagraph()
            flushBulletList()
            flushNumberedList()
        }

        return blocks
    }
}

public struct MarkdownContentView: View {
    let content: String

    public init(content: String) {
        self.content = content
    }

    private var blocks: [MarkdownBlock] {
        MarkdownParser.parse(content)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    HeadingBlockView(level: level, text: text)
                case .codeBlock(_, let language, let code):
                    CodeBlockView(language: language, code: code)
                case .blockquote(_, let text):
                    BlockquoteView(text: text)
                case .bulletList(_, let items):
                    BulletListView(items: items)
                case .numberedList(_, let items):
                    NumberedListView(items: items)
                case .divider:
                    Divider()
                        .padding(.vertical, 4)
                case .paragraph(_, let text):
                    InlineMarkdownTextView(text: text)
                }
            }
        }
        .textSelection(.enabled)
    }
}

private struct HeadingBlockView: View {
    let level: Int
    let text: String

    var body: some View {
        Group {
            switch level {
            case 1:
                Text(text)
                    .font(.title2)
                    .fontWeight(.bold)
            case 2:
                Text(text)
                    .font(.title3)
                    .fontWeight(.bold)
            case 3:
                Text(text)
                    .font(.headline)
                    .fontWeight(.semibold)
            default:
                Text(text)
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
        }
        .padding(.top, 2)
    }
}

private struct CodeBlockView: View {
    let language: String
    let code: String

    @UIState private var copied: Bool = false

    private var displayLanguage: String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "code" : trimmed.lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header bar with language badge and copy button
            HStack {
                Text(displayLanguage)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    copyToClipboard()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                        Text(copied ? String(localized: "chat.markdown.copied") : String(localized: "chat.markdown.copy"))
                            .font(.caption2)
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12))

            Divider()

            // Code Content
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(3)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private func copyToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
        withAnimation {
            copied = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                copied = false
            }
        }
    }
}

private struct BlockquoteView: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.accentColor)
                .frame(width: 3.5)

            InlineMarkdownTextView(text: text)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct BulletListView: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•")
                        .font(.body)
                        .foregroundStyle(.tint)
                        .frame(width: 8, alignment: .center)

                    InlineMarkdownTextView(text: item)
                }
            }
        }
    }
}

private struct NumberedListView: View {
    let items: [(number: Int, text: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(pair.number).")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .trailing)

                    InlineMarkdownTextView(text: pair.text)
                }
            }
        }
    }
}

private struct InlineMarkdownTextView: View {
    let text: String

    var body: some View {
        if let attributed = try? AttributedString(markdown: text, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attributed)
                .font(.body)
                .lineSpacing(2)
        } else {
            Text(text)
                .font(.body)
                .lineSpacing(2)
        }
    }
}
