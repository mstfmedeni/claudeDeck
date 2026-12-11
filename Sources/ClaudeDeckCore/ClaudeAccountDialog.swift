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
///
/// Picking it opens a second dialog that confirms the copy, with "Go Back" preselected:
///
///     Copy this session to someone@example.com?
///     Continuing this conversation in a new account shares its history, …
///       Continue
///     ❯ Go Back
///
/// Both belong to the same account move (between the owner's own accounts), so ClaudeDeck
/// answers "Continue" there too; otherwise the session sat idle on the confirmation.
public enum ClaudeAccountDialog {
    public static let title = "This session belongs to another account"
    public static let confirmTitle = "Copy this session to "

    /// Which of the two dialogs is on screen.
    public enum Kind: String, Sendable {
        /// "This session belongs to another account": answered with "Copy to … and continue".
        case belongsToAnother
        /// "Copy this session to …?": answered with "Continue".
        case confirmCopy
    }

    /// One dialog: how its title reads, its first option, and the option ClaudeDeck picks.
    struct Spec: Sendable {
        var kind: Kind
        var isTitle: @Sendable (String) -> Bool
        var isFirst: @Sendable (String) -> Bool
        var isTarget: @Sendable (String) -> Bool
        /// The row the pointer starts on (the one a bare Return picks); it must be on screen.
        var opensOn: @Sendable (String) -> Bool
    }

    static let specs: [Spec] = [
        Spec(kind: .belongsToAnother,
             isTitle: { $0.contains(title) },
             isFirst: { $0.hasPrefix("Exit Claude Code") },
             isTarget: { $0.hasPrefix("Copy to ") && $0.contains("and continue") },
             opensOn: { $0.hasPrefix("Exit Claude Code") }),
        Spec(kind: .confirmCopy,
             isTitle: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(confirmTitle) },
             isFirst: { $0 == "Continue" },
             isTarget: { $0 == "Continue" },
             opensOn: { $0 == "Go Back" }),
    ]

    /// One of the dialogs is on the visible screen: its title, then its first option and the
    /// option ClaudeDeck picks, within the last `window` lines.
    public static func shows(_ lines: [String], window: Int = 30) -> Bool {
        answer(lines, applicationCursor: false, window: window) != nil
    }

    /// The keys that move the pointer from where it is to "Copy to … and continue" (or, in the
    /// confirmation, "Continue"), then Return. nil when neither dialog is on screen.
    public static func copyKeys(_ lines: [String], applicationCursor: Bool, window: Int = 30) -> [String]? {
        answer(lines, applicationCursor: applicationCursor, window: window)?.keys
    }

    /// The dialog on screen (the one whose title is lowest, i.e. drawn last) and the keys that
    /// answer it. `applicationCursor`: Down is `ESC O B` there.
    public static func answer(_ lines: [String], applicationCursor: Bool,
                              window: Int = 30) -> (kind: Kind, keys: [String])? {
        let tail = Array(lines.suffix(window))
        var best: (title: Int, kind: Kind, rows: Rows)?
        for spec in specs {
            guard let found = layout(tail, spec: spec), found.title >= (best?.title ?? -1) else { continue }
            best = (found.title, spec.kind, found.rows)
        }
        guard let best else { return nil }
        let down = applicationCursor ? "\u{1B}OB" : "\u{1B}[B"
        let up = applicationCursor ? "\u{1B}OA" : "\u{1B}[A"
        // No pointer seen: where the dialog opens (Exit; Go Back in the confirmation).
        let from = best.rows.pointer ?? best.rows.opens
        let steps = best.rows.target - from
        let moves = steps >= 0 ? Array(repeating: down, count: steps) : Array(repeating: up, count: -steps)
        return (best.kind, moves + ["\r"])
    }

    /// Row indices (in option order, 0 = the first option) of the target and the pointer.
    struct Rows: Equatable {
        var target: Int
        var opens: Int
        var pointer: Int?
    }

    static func layout(_ tail: [String], spec: Spec) -> (title: Int, rows: Rows)? {
        guard let title = tail.lastIndex(where: spec.isTitle) else { return nil }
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
        // Lines before the first option (the "Started as / Logged in as" block, the "shares its
        // history" note) aren't options.
        guard let first = options.firstIndex(where: { spec.isFirst($0.text) }) else { return nil }
        let rows = Array(options[first...])
        guard let target = rows.firstIndex(where: { spec.isTarget($0.text) }) else { return nil }
        // The options end at the footer ("enter to confirm · esc to …").
        let footer = rows.firstIndex(where: { $0.text.hasPrefix("enter to") || $0.text.contains("esc to") }) ?? rows.count
        let shown = rows[..<max(footer, target + 1)]
        guard let opens = shown.firstIndex(where: { spec.opensOn($0.text) }) else { return nil }
        // The pointer may sit below the target ("Go Back" under "Continue").
        let pointer = shown.firstIndex(where: \.pointed)
        return (title, Rows(target: target, opens: opens, pointer: pointer))
    }
}
