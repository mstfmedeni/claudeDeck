import ClaudeDeckCore
import Foundation

/// Claude Code asks "This session belongs to another account" when a conversation started on one
/// account is resumed on another, with "Exit Claude Code" preselected (ClaudeAccountDialog). Every
/// account move resumes that way, so ClaudeDeck answers "Copy to … and continue" itself, then
/// "Continue" in the "Copy this session to …?" confirmation that follows (Go Back preselected),
/// and nothing it types meanwhile (a queued message, the continue after a limit) may press
/// Return into either dialog.
extension AppModel {
    /// Answers the dialog when it's on the session's screen. true: it was there (keys sent now,
    /// or a moment ago and still on their way, or the next dialog may still be coming); the
    /// caller types nothing yet.
    @discardableResult
    func resolveAccountDialog(_ id: UUID) -> Bool {
        guard terminals.isRunning(id), !terminals.readOnlySessions.contains(id),
              let view = terminals.view(for: id) else { return false }
        let screen = TerminalCapture.screen(of: view, scrollback: 0)
        let lines = screen.lines.map { $0.map(\.text).joined() }
        guard let (kind, keys) = ClaudeAccountDialog.answer(lines, applicationCursor: screen.applicationCursor) else {
            // Just answered one: its keys may still be on their way, or the confirmation that
            // "Copy to … and continue" opens isn't drawn yet. A Return typed now could land in
            // it and pick Go Back, so callers keep waiting a moment.
            if let answered = accountDialogAnswered[id], Date().timeIntervalSince(answered.at) < 5 { return true }
            return false
        }
        // The same dialog answered a moment ago: its keys are still on their way (or the screen
        // hasn't redrawn yet). The confirmation that follows is a different dialog: answer it.
        if let answered = accountDialogAnswered[id], answered.kind == kind,
           Date().timeIntervalSince(answered.at) < 4 { return true }
        accountDialogAnswered[id] = (kind, Date())
        let name = deck.session(id)?.name ?? id.uuidString
        let what = switch kind {
        case .belongsToAnother: "Claude Code said the conversation belongs to another account; chose “Copy to … and continue”"
        case .confirmCopy: "Claude Code asked to confirm copying the conversation to this account; chose “Continue”"
        }
        logAgent("ClaudeDeck", inbound: false, "\(name): \(what)")
        Task { @MainActor [weak self] in
            for key in keys {
                guard let self, self.terminals.isRunning(id) else { return }
                self.terminals.type(key, into: id)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return true
    }

    /// After a resume: watches its first moments for the dialogs and answers them. It keeps
    /// watching after the first answer, since "Copy to … and continue" opens the confirmation;
    /// it stops once a dialog was answered and none has been on screen for a few seconds.
    func watchAccountDialog(_ id: UUID, launched: Date) {
        Task { @MainActor [weak self] in
            let until = Date().addingTimeInterval(45)
            var lastSeen: Date?
            while Date() < until {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, self.launchedAt[id] == launched else { return }
                if !self.terminals.isRunning(id) { continue }
                if self.resolveAccountDialog(id) {
                    lastSeen = Date()
                } else if let lastSeen, Date().timeIntervalSince(lastSeen) > 8 {
                    return
                }
            }
        }
    }
}
