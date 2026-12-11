import Foundation

/// Claude Code (2.1.3xx) asks before it resumes a conversation started on another account:
///
///     This session belongs to another account
///     ❯ Exit Claude Code
///       Change login
///       Copy to someone@example.com and continue
///
/// "Exit" is preselected, so the Return of any message typed after a resume on another account
/// (a move off a used-up account, the way back, a `send` that resumes it) ended the process with
/// code 0 a few seconds later. `--allow-account-switch` only works with `--print`. ClaudeDeck
/// picks "Copy to … and continue" itself, before anything else is typed.
public enum ClaudeAccountDialog {
    public static let title = "This session belongs to another account"
    static let exitRow = "Exit Claude Code"
    static let copyPrefix = "Copy to "
    static let copySuffix = "and continue"

    /// The dialog is on the visible screen (top to bottom): its title, then its Exit row and its
    /// "Copy to … and continue" row, within the last `window` lines.
    public static func shows(_ lines: [String], window: Int = 30) -> Bool {
        layout(lines, window: window) != nil
    }

    /// The keys that move the pointer from where it is to "Copy to … and continue", then Return.
    /// nil when the dialog isn't on screen. `applicationCursor`: Down is `ESC O B` there.
    public static func copyKeys(_ lines: [String], applicationCursor: Bool, window: Int = 30) -> [String]? {
        guard let rows = layout(lines, window: window) else { return nil }
        let down = applicationCursor ? "\u{1B}OB" : "\u{1B}[B"
        let up = applicationCursor ? "\u{1B}OA" : "\u{1B}[A"
        // No pointer seen: the dialog opens on its first row (Exit).
        let from = rows.pointer ?? rows.exit
        let steps = rows.copy - from
        let moves = steps >= 0 ? Array(repeating: down, count: steps) : Array(repeating: up, count: -steps)
        return moves + ["\r"]
    }

    /// Row indices (in option order, 0 = the first option) of the dialog's options.
    struct Rows: Equatable {
        var exit: Int
        var copy: Int
        var pointer: Int?
    }

    static func layout(_ lines: [String], window: Int) -> Rows? {
        let tail = Array(lines.suffix(window))
        guard let title = tail.lastIndex(where: { $0.contains(Self.title) }) else { return nil }
        // The options are the non-empty lines after the title that look like rows.
        var options: [(text: String, pointed: Bool)] = []
        for line in tail[(title + 1)...] {
            var text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            var pointed = false
            if text.hasPrefix("❯") || text.hasPrefix(">") {
                pointed = true
                text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // A numbered list ("1. Exit Claude Code") reads the same.
            if let dot = text.firstIndex(of: "."), text[..<dot].allSatisfy(\.isNumber), !text[..<dot].isEmpty {
                text = String(text[text.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
            }
            options.append((text, pointed))
        }
        // Lines before the first option (the "Started as / Logged in as" block) aren't options.
        guard let exit = options.firstIndex(where: { $0.text.hasPrefix(exitRow) }) else { return nil }
        let rows = Array(options[exit...])
        guard let copy = rows.firstIndex(where: { $0.text.hasPrefix(copyPrefix) && $0.text.contains(copySuffix) }) else { return nil }
        return Rows(exit: 0, copy: copy, pointer: rows[...copy].firstIndex(where: \.pointed))
    }
}
