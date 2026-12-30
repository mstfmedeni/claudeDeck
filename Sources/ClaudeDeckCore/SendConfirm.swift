import Foundation

/// `claudedeck send --enter` into a Claude session: did the text reach Claude?
///
/// Typed text is not always taken. Its Return can be lost (the turn was just ending, Claude Code
/// was busy drawing), and a draft left in the prompt box is wiped when ClaudeDeck types into it
/// next (`clearDraft` before `/compact` or the HANDOFF message). During `/compact` Claude Code
/// takes no input at all. So a send is held while ClaudeDeck compacts the session, and after
/// typing, the session's transcript is read until it records the text: as a prompt (a `user`
/// entry) or in Claude Code's own queue (a `queue-operation` enqueue, a `queued_command`).
/// Pure logic; the app reads the transcript and the screen (AppModel+SessionCLI).
public enum SendConfirm {
    /// How long a send waits for its text to show up in the transcript.
    public static let window: TimeInterval = 12
    /// While waiting, a text still sitting in the prompt box gets Return again this often.
    public static let returnEvery: TimeInterval = 3
    /// How much of the text's start (spaces squeezed) is looked for.
    static let probeLength = 40
    /// A `/compact` the hook reported longer ago than this no longer holds sends (a failed one
    /// never reports its end).
    public static let compactStale: TimeInterval = 15 * 60

    /// The start of a message, spaces squeezed (newlines too), as the transcript keeps it.
    public static func probe(_ text: String) -> String? {
        let squeezed = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(probeLength))
        return squeezed.isEmpty ? nil : squeezed
    }

    /// Whether transcript lines (JSONL, as appended since the text was typed) record `text`.
    public static func recorded(_ text: String, in lines: String) -> Bool {
        guard let probe = probe(text) else { return false }
        for line in lines.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            for candidate in texts(of: entry) {
                let squeezed = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if squeezed.contains(probe) { return true }
            }
        }
        return false
    }

    /// The texts a transcript entry records as given to Claude.
    static func texts(of entry: [String: Any]) -> [String] {
        switch entry["type"] as? String {
        case "user":
            guard let message = entry["message"] as? [String: Any] else { return [] }
            if let content = message["content"] as? String { return [content] }
            let blocks = message["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        case "queue-operation":
            guard entry["operation"] as? String == "enqueue", let content = entry["content"] as? String else { return [] }
            return [content]
        default:
            guard let attachment = entry["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command",
                  let prompt = attachment["prompt"] as? String else { return [] }
            return [prompt]
        }
    }

    /// A `/compact` is running: the hook's last event is the prompt `/compact` (typed by anyone),
    /// the session is still working on it, and it isn't stale.
    public static func hookCompacting(event: String?, state: SessionActivity?, detail: String?, updatedAt: Date?, now: Date) -> Bool {
        guard event == "UserPromptSubmit", state == .running, let detail, let updatedAt else { return false }
        let command = detail.trimmingCharacters(in: .whitespaces)
        guard command == "/compact" || command.hasPrefix("/compact ") else { return false }
        return now.timeIntervalSince(updatedAt) < compactStale
    }

    /// The prompt box still holds the typed text: as itself, or as Claude Code's placeholder for
    /// a long paste ("[Pasted text #1 +12 lines]").
    /// Only the box counts, and a placeholder only when it is all the box holds (not the owner's
    /// own draft with a paste in it).
    public static func holds(_ text: String, screen lines: [String]) -> Bool {
        switch QueueWatchdog.screen(lines: lines, typed: text) {
        case .holdsTyped: return true
        case .otherText:
            guard let box = QueueWatchdog.promptBox(lines: lines) else { return false }
            return box.range(of: #"^\[Pasted text #\d+( \+\d+ lines)?\]$"#, options: .regularExpression) != nil
        default: return false
        }
    }

    /// How a send ended.
    public enum Outcome: Equatable, Sendable {
        /// The transcript records it.
        case confirmed
        /// Not taken: it went into ClaudeDeck's queue for the session instead (cleared out of the
        /// prompt box first when it sat there), and goes in once the session is free.
        case queued
        /// Typed, but after the window the transcript doesn't record it, it isn't in the prompt
        /// box, and the session started something since: it may have been taken in a form not
        /// recognised, or lost. Not queued again (that could send it twice).
        case unconfirmed
        /// No transcript to read (Claude never reported one): typed, not checked.
        case unchecked
    }

    /// What to do once the window is over without the transcript recording the text.
    /// `holdsText`: the prompt box still shows it. `sessionMovedOn`: a hook event (a prompt, a
    /// tool) arrived after the text was typed, so Claude may have taken it.
    public static func afterWindow(holdsText: Bool, sessionMovedOn: Bool) -> Outcome {
        if holdsText { return .queued }
        return sessionMovedOn ? .unconfirmed : .queued
    }
}
