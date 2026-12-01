import Testing
@testable import ClaudeDeckCore

/// The inbox's markdown blocks, the collapse rule (long bodies, cut at a block boundary) and
/// which code blocks are commands to run in the posting session.
@Suite struct InboxMarkdownTests {
    @Test func blocksKeepTheInfoStringAndLineBreaks() {
        let blocks = InboxMarkdown.blocks("# Başlık\nbir\niki\n\n- a\n  - b\n1. c\n> alıntı\n\n```sh run\n! make\n```\n---")
        #expect(blocks == [
            .heading(level: 1, text: "Başlık"),
            .paragraph("bir\niki"),
            .bullet(depth: 0, marker: "•", text: "a"),
            .bullet(depth: 1, marker: "•", text: "b"),
            .bullet(depth: 0, marker: "1.", text: "c"),
            .quote("alıntı"),
            .code(info: "sh run", text: "! make"),
            .rule,
        ])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(InboxMarkdown.blocks("x\n```\na\nb") == [.paragraph("x"), .code(info: "", text: "a\nb")])
    }

    @Test func tablesAreBlocks() {
        let blocks = InboxMarkdown.blocks("| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(blocks == [.table(header: ["a", "b"], rows: [["1", "2"]])])
    }

    // MARK: Collapse

    @Test func longMeansOverTwentyLinesOrFifteenHundredCharacters() {
        #expect(!InboxMarkdown.isLong(Array(repeating: "x", count: 20).joined(separator: "\n")))
        #expect(InboxMarkdown.isLong(Array(repeating: "x", count: 21).joined(separator: "\n")))
        #expect(!InboxMarkdown.isLong(String(repeating: "a", count: 1_500)))
        #expect(InboxMarkdown.isLong(String(repeating: "a", count: 1_501)))
    }

    @Test func thePreviewEndsAtABlockAndNeverInsideAFence() {
        let lines = (1...30).map { "satır \($0)" }.joined(separator: "\n")
        let blocks = InboxMarkdown.blocks("Giriş\n\n```\n\(lines)\n```\n\nSon")
        let preview = InboxMarkdown.preview(blocks)
        #expect(preview.cut)
        #expect(preview.blocks == [.paragraph("Giriş")])
    }

    @Test func aHugeFirstBlockIsShortenedOnItsOwn() {
        let code = (1...40).map { "line \($0)" }.joined(separator: "\n")
        let preview = InboxMarkdown.preview([.code(info: "", text: code)])
        #expect(preview.cut)
        guard case .code(_, let text) = preview.blocks.first else { Issue.record("not code"); return }
        #expect(text.split(separator: "\n").count == InboxMarkdown.previewLines - 1)
        let paragraph = String(repeating: "kelime ", count: 400)
        guard case .paragraph(let short) = InboxMarkdown.preview([.paragraph(paragraph)]).blocks.first else { Issue.record("not text"); return }
        #expect(short.count <= InboxMarkdown.previewCharacters + 1)
        #expect(short.hasSuffix("…"))
    }

    @Test func aShortBodyIsWhole() {
        let blocks = InboxMarkdown.blocks("bir\n\niki")
        #expect(InboxMarkdown.preview(blocks) == (blocks, false))
    }

    // MARK: Run blocks

    @Test func shellEscapeBlocksRun() {
        #expect(InboxMarkdown.runLines(info: "sh", code: "! ./migrate.sh --step 42\n\n! echo ok") == ["! ./migrate.sh --step 42", "! echo ok"])
    }

    @Test func mixedOrPlainBlocksDoNot() {
        #expect(InboxMarkdown.runLines(info: "sh", code: "! make\nmake test") == nil)
        #expect(InboxMarkdown.runLines(info: "", code: "psql -c 'select 1'") == nil)
        #expect(InboxMarkdown.runLines(info: "", code: "!make") == nil)
        #expect(InboxMarkdown.runLines(info: "", code: "   ") == nil)
    }

    @Test func aRunMarkAddsTheEscape() {
        #expect(InboxMarkdown.runLines(info: "run", code: "make deploy\n! make check") == ["! make deploy", "! make check"])
        #expect(InboxMarkdown.runLines(info: "sh run", code: "ls") == ["! ls"])
        #expect(InboxMarkdown.runLines(info: "sh {claudedeck-run}", code: "ls") == ["! ls"])
        #expect(InboxMarkdown.runLines(info: "running", code: "ls") == nil)
    }

    @Test func tooManyLinesIsNotACommand() {
        let lines = (1...21).map { "! echo \($0)" }.joined(separator: "\n")
        #expect(InboxMarkdown.runLines(info: "", code: lines) == nil)
    }
}
