import Foundation

// The Owner Inbox's markdown, split into blocks the Mac and the phone draw the same way
// (headings, paragraphs with their line breaks, lists, quotes, code blocks with their info
// string, rules, tables), plus the rules around them: when a body is long enough to collapse,
// where the collapsed part ends (always at a block boundary, never inside a code fence), and
// which code blocks are commands the owner can run in the posting session.

public enum InboxMarkdown {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        /// Inline markdown; line breaks inside it kept.
        case paragraph(String)
        /// `depth` 0 for a top-level item; `marker` "•" or "1." as written.
        case bullet(depth: Int, marker: String, text: String)
        case quote(String)
        /// `info`: the fence's info string (`sh`, `run`…), "" when none.
        case code(info: String, text: String)
        case rule
        case table(header: [String], rows: [[String]])
    }

    /// The blocks of `text`. An unclosed fence runs to the end (as code).
    public static func blocks(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var paragraph: [String] = []
        var quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            paragraph = []
            quote = []
        }
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let fence = String(line.prefix(3))
                let info = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(info: info, text: code.joined(separator: "\n")))
                i += 1
                continue
            }
            if MarkdownBlocks.isRow(raw), i + 1 < lines.count, MarkdownBlocks.isSeparator(lines[i + 1]) {
                flush()
                let header = MarkdownBlocks.cells(raw)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, MarkdownBlocks.isRow(lines[i]) {
                    var row = MarkdownBlocks.cells(lines[i])
                    row += Array(repeating: "", count: max(0, header.count - row.count))
                    rows.append(Array(row.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }
            i += 1
            if line.isEmpty { flush(); continue }
            if line == "---" || line == "***" || line == "___" { flush(); blocks.append(.rule); continue }
            if let match = line.firstMatch(of: /^(#{1,6})\s+(.+?)\s*#*\s*$/) {
                flush()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
                continue
            }
            if line.hasPrefix(">") {
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            let depth = min(4, raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2)
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                flush()
                blocks.append(.bullet(depth: depth, marker: "•", text: String(line.dropFirst(2))))
                continue
            }
            if let match = line.firstMatch(of: /^(\d{1,3})[.)]\s+(.*)$/) {
                flush()
                blocks.append(.bullet(depth: depth, marker: "\(match.1).", text: String(match.2)))
                continue
            }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] }
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    // MARK: Long bodies

    /// A body collapses when it has more than this many lines or characters.
    public static let collapseLines = 20
    public static let collapseCharacters = 1_500
    /// What a collapsed body still shows (about).
    public static let previewLines = 12
    public static let previewCharacters = 900

    /// Longer than `collapseLines` lines or `collapseCharacters` characters.
    public static func isLong(_ text: String) -> Bool {
        text.count > collapseCharacters || text.split(separator: "\n", omittingEmptySubsequences: false).count > collapseLines
    }

    /// About how many lines a block takes (a paragraph wraps at ~90 characters).
    static func weight(_ block: Block) -> (lines: Int, characters: Int) {
        func wrapped(_ text: String) -> Int {
            text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + 89) / 90) }
        }
        switch block {
        case .heading(_, let text): return (1, text.count)
        case .paragraph(let text), .quote(let text): return (wrapped(text), text.count)
        case .bullet(_, _, let text): return (wrapped(text), text.count)
        case .code(_, let text): return (text.split(separator: "\n", omittingEmptySubsequences: false).count + 1, text.count)
        case .rule: return (1, 0)
        case .table(let header, let rows): return (rows.count + 2, (rows + [header]).joined().joined().count)
        }
    }

    /// The first blocks of `blocks` that fit the preview budget, cut at a block boundary (a
    /// code fence is never split open). A first block bigger than the whole budget is shortened
    /// on its own: a code block or table to its first lines, a paragraph at a word. `cut` says
    /// whether anything was left out.
    public static func preview(_ blocks: [Block], lines: Int = previewLines, characters: Int = previewCharacters) -> (blocks: [Block], cut: Bool) {
        var out: [Block] = []
        var usedLines = 0
        var usedCharacters = 0
        for block in blocks {
            let weight = weight(block)
            if usedLines + weight.lines <= lines, usedCharacters + weight.characters <= characters {
                out.append(block)
                usedLines += weight.lines
                usedCharacters += weight.characters
                continue
            }
            if out.isEmpty { out.append(shortened(block, lines: lines, characters: characters)) }
            return (out, true)
        }
        return (out, false)
    }

    static func shortened(_ block: Block, lines: Int, characters: Int) -> Block {
        switch block {
        case .code(let info, let text):
            return .code(info: info, text: text.split(separator: "\n", omittingEmptySubsequences: false).prefix(max(1, lines - 1)).joined(separator: "\n"))
        case .table(let header, let rows):
            return .table(header: header, rows: Array(rows.prefix(max(1, lines - 2))))
        case .paragraph(let text): return .paragraph(cut(text, characters))
        case .quote(let text): return .quote(cut(text, characters))
        case .bullet(let depth, let marker, let text): return .bullet(depth: depth, marker: marker, text: cut(text, characters))
        default: return block
        }
    }

    /// At most `max` characters, ending at a word, with "…".
    static func cut(_ text: String, _ max: Int) -> String {
        guard text.count > max else { return text }
        let head = text.prefix(max)
        let end = head.lastIndex(where: { $0 == " " || $0 == "\n" }) ?? head.endIndex
        return String(head[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    // MARK: Commands to run in the session

    /// The lines to type into the posting session for a code block, or nil when it isn't one:
    /// a block whose every non-empty line starts with `! ` (Claude Code's shell escape), or a
    /// block the agent marked with `run` in its info string (```run, ```sh run): its lines get
    /// the `! ` when they lack it. Each line is typed as its own prompt, never automatically.
    public static func runLines(info: String, code: String) -> [String]? {
        let lines = code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 20 else { return nil }
        let words = info.lowercased().split(whereSeparator: { $0 == " " || $0 == "," || $0 == "{" || $0 == "}" }).map(String.init)
        if words.contains("run") || words.contains("claudedeck-run") {
            return lines.map { $0.hasPrefix("!") ? $0 : "! " + $0 }
        }
        guard lines.allSatisfy({ $0.hasPrefix("! ") && $0.count > 2 }) else { return nil }
        return lines
    }
}
