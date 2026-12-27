import Foundation
import Testing
@testable import MLXStationApp

@Suite("Markdown Parser Tests")
struct MarkdownParserTests {

    @Test func headings() {
        let input = """
        # Title 1
        Some text
        ## Subtitle 2
        ### Section 3
        """
        let blocks = MarkdownParser.parse(input)
        #expect(blocks.count == 4)

        if case .heading(_, let level, let text) = blocks[0] {
            #expect(level == 1)
            #expect(text == "Title 1")
        } else {
            Issue.record("Expected heading block")
        }

        if case .paragraph(_, let text) = blocks[1] {
            #expect(text == "Some text")
        } else {
            Issue.record("Expected paragraph block")
        }

        if case .heading(_, let level, let text) = blocks[2] {
            #expect(level == 2)
            #expect(text == "Subtitle 2")
        } else {
            Issue.record("Expected heading block")
        }
    }

    @Test func codeBlocks() {
        let inputClosed = """
        Here is swift code:
        ```swift
        func greet() -> String {
            return "hello"
        }
        ```
        That's it!
        """
        let blocksClosed = MarkdownParser.parse(inputClosed)
        #expect(blocksClosed.count == 3)

        if case .codeBlock(_, let lang, let code) = blocksClosed[1] {
            #expect(lang == "swift")
            #expect(code.contains("func greet()"))
        } else {
            Issue.record("Expected code block")
        }

        // Test unclosed fence (streaming defense)
        let inputUnclosed = """
        Thinking...
        ```python
        print("streaming in progress..."
        """
        let blocksUnclosed = MarkdownParser.parse(inputUnclosed)
        #expect(blocksUnclosed.count == 2)
        if case .codeBlock(_, let lang, let code) = blocksUnclosed[1] {
            #expect(lang == "python")
            #expect(code.contains("streaming in progress..."))
        } else {
            Issue.record("Streaming code block should be handled safely")
        }
    }

    @Test func listsAndQuotes() {
        let input = """
        - Bullet item 1
        * Bullet item 2
        1. Numbered item 1
        > This is a quote
        ---
        """
        let blocks = MarkdownParser.parse(input)
        #expect(blocks.count == 4)

        if case .bulletList(_, let items) = blocks[0] {
            #expect(items == ["Bullet item 1", "Bullet item 2"])
        } else {
            Issue.record("Expected bullet list")
        }

        if case .numberedList(_, let items) = blocks[1] {
            #expect(items.count == 1)
            #expect(items.first?.number == 1)
            #expect(items.first?.text == "Numbered item 1")
        } else {
            Issue.record("Expected numbered list")
        }

        if case .blockquote(_, let text) = blocks[2] {
            #expect(text == "This is a quote")
        } else {
            Issue.record("Expected blockquote")
        }

        if case .divider = blocks[3] {
            // Success
        } else {
            Issue.record("Expected divider")
        }
    }
}
