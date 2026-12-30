import Foundation

/// Safety net for the prompt queue of a running Claude session: when nothing has gone in for a
/// while although the screen shows Claude's prompt box empty and idle, the next message is typed
/// anyway (and stale "waiting" flags are dropped). Pure decision logic; the app reads the screen
/// and the flags and acts on the verdict (AppModel+QueueWatchdog).
public enum QueueWatchdog {
    /// How often running sessions with a queue are looked at.
    public static let checkInterval: TimeInterval = 15
    /// How long a queue may go without a delivery before it counts as stuck.
    public static let stuckAfter: TimeInterval = 90

    /// What Claude Code's screen shows at the bottom.
    public enum Screen: Equatable, Sendable {
        /// The prompt box (between the last two ─── rules) is empty and no turn is running.
        case emptyPrompt
        /// The prompt box still holds the message that was typed last: its Return was lost.
        case holdsTyped
        /// The prompt box holds other text (someone is typing): left alone.
        case otherText
        /// A turn is running ("esc to interrupt").
        case busy
        /// No prompt box: a permission prompt, a question, a menu, or a screen not understood.
        case noPrompt
    }

    /// Reads the bottom rows of the screen (plain text, one string per row). `typed` is the start
    /// of the last message typed into the session, to recognise it still sitting in the box.
    public static func screen(lines: [String], typed: String?) -> Screen {
        let rows = Array(lines.suffix(16))
        if rows.contains(where: { $0.localizedCaseInsensitiveContains("to interrupt") }) { return .busy }
        guard let box = promptBox(lines: rows) else { return .noPrompt }
        if box.isEmpty || box.hasPrefix("Try \"") { return .emptyPrompt }
        if let typed = probe(typed), typed.count >= 3, box.contains(typed) { return .holdsTyped }
        return .otherText
    }

    /// The prompt box's text (between the last two ─── rules of the bottom rows, after the prompt
    /// marker, spaces squeezed); nil when there is no box.
    public static func promptBox(lines: [String]) -> String? {
        let rows = Array(lines.suffix(16))
        let rules = rows.indices.filter { index in
            let line = rows[index].trimmingCharacters(in: .whitespaces)
            return line.count >= 20 && line.allSatisfy { $0 == "─" }
        }
        guard rules.count >= 2, let bottom = rules.last else { return nil }
        let top = rules[rules.count - 2]
        guard bottom - top > 1 else { return nil }
        var box = rows[(top + 1)..<bottom].joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // The prompt marker, then the text (or Claude Code's placeholder hint).
        for marker in [">", "❯"] where box.hasPrefix(marker) {
            box = String(box.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return box
    }

    /// The start of a message, spaces squeezed, as it shows in the prompt box.
    public static func probe(_ text: String?) -> String? {
        guard let text else { return nil }
        let squeezed = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(24))
        return squeezed.isEmpty ? nil : squeezed
    }

    /// What the app knows about one running Claude session with a non-empty queue.
    public struct Facts: Equatable, Sendable {
        /// The hook's last state (nil: none since the process started).
        public var hookState: SessionActivity?
        /// When the hook last reported.
        public var hookUpdatedAt: Date?
        /// A queued message went in at this time and Claude hasn't shown it took it (`queueAwaiting`).
        public var awaitingSince: Date?
        /// The last time a queued message went in (nil: not since launch).
        public var lastDelivery: Date?
        /// When the oldest queued message was queued.
        public var oldestQueuedAt: Date
        /// An account move, a restart or a start-up is under way: the queue waits for it.
        public var held: Bool
        public var screen: Screen

        public init(hookState: SessionActivity?, hookUpdatedAt: Date?, awaitingSince: Date?, lastDelivery: Date?,
                    oldestQueuedAt: Date, held: Bool, screen: Screen) {
            self.hookState = hookState
            self.hookUpdatedAt = hookUpdatedAt
            self.awaitingSince = awaitingSince
            self.lastDelivery = lastDelivery
            self.oldestQueuedAt = oldestQueuedAt
            self.held = held
            self.screen = screen
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// Nothing to do (not stuck, or not safe to type).
        case wait
        /// Stuck, but the screen doesn't allow a rescue: worth one log line.
        case stuck(stuckFor: TimeInterval, reason: String)
        /// The last message still sits in the prompt box: press Return.
        case pressReturn(stuckFor: TimeInterval, reason: String)
        /// Clear the stale flags and type the next queued message.
        case deliver(stuckFor: TimeInterval, reason: String)
    }

    public static func decide(_ facts: Facts, now: Date = Date()) -> Verdict {
        let since = max(facts.lastDelivery ?? .distantPast, facts.oldestQueuedAt)
        let stuckFor = now.timeIntervalSince(since)
        guard stuckFor > stuckAfter else { return .wait }
        if facts.held { return .stuck(stuckFor: stuckFor, reason: "held for an account move or start-up") }
        // Never into a permission prompt or a question.
        if facts.hookState?.isBlocked == true {
            // Logged, never typed into: an answered prompt whose state lingers shows up here.
            return .stuck(stuckFor: stuckFor, reason: facts.screen == .emptyPrompt
                ? "the hook says a prompt is open, but the prompt box is empty"
                : "a permission prompt or question is on screen")
        }
        let hookAge = facts.hookUpdatedAt.map { now.timeIntervalSince($0) } ?? .infinity
        switch facts.screen {
        case .busy:
            return .wait
        case .noPrompt:
            return .stuck(stuckFor: stuckFor, reason: "no empty prompt box on screen")
        case .otherText:
            return .stuck(stuckFor: stuckFor, reason: "the prompt box holds other text")
        case .holdsTyped:
            return .pressReturn(stuckFor: stuckFor, reason: "its message sat in the prompt box (Return lost)")
        case .emptyPrompt:
            // "Running" with an idle screen: only once the hook has been silent as long, so a turn
            // between two screen redraws isn't taken for a finished one.
            if facts.hookState == .running, hookAge <= stuckAfter { return .wait }
            let reason: String
            if facts.hookState == .running {
                reason = "hook stuck on running for \(Int(hookAge)) s (turn ended without Stop)"
            } else if facts.awaitingSince != nil {
                reason = "a typed message was never seen taken up"
            } else if facts.hookState == nil {
                reason = "no hook state since start"
            } else {
                reason = "idle, but no delivery happened"
            }
            return .deliver(stuckFor: stuckFor, reason: reason)
        }
    }
}
