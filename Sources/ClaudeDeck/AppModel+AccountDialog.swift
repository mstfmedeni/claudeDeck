import ClaudeDeckCore
import Foundation

/// Claude Code asks "This session belongs to another account" when a conversation started on one
/// account is resumed on another, with "Exit Claude Code" preselected (ClaudeAccountDialog). Every
/// account move resumes that way, so ClaudeDeck answers "Copy to … and continue" itself, and
/// nothing it types meanwhile (a queued message, the continue after a limit) may press Return
/// into the dialog.
extension AppModel {
    /// Answers the dialog when it's on the session's screen. true: it was there (keys sent now,
    /// or a moment ago and still on their way); the caller types nothing yet.
    @discardableResult
    func resolveAccountDialog(_ id: UUID) -> Bool {
        guard terminals.isRunning(id), !terminals.readOnlySessions.contains(id),
              let view = terminals.view(for: id) else { return false }
        let screen = TerminalCapture.screen(of: view, scrollback: 0)
        let lines = screen.lines.map { $0.map(\.text).joined() }
        guard let keys = ClaudeAccountDialog.copyKeys(lines, applicationCursor: screen.applicationCursor) else { return false }
        if let answered = accountDialogAnswered[id], Date().timeIntervalSince(answered) < 4 { return true }
        accountDialogAnswered[id] = Date()
        let name = deck.session(id)?.name ?? id.uuidString
        logAgent("ClaudeDeck", inbound: false,
                 "\(name): Claude Code said the conversation belongs to another account; chose “Copy to … and continue”")
        Task { @MainActor [weak self] in
            for key in keys {
                guard let self, self.terminals.isRunning(id) else { return }
                self.terminals.type(key, into: id)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return true
    }

    /// After a resume: watches its first moments for the dialog and answers it.
    func watchAccountDialog(_ id: UUID, launched: Date) {
        Task { @MainActor [weak self] in
            let until = Date().addingTimeInterval(45)
            while Date() < until {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, self.launchedAt[id] == launched else { return }
                if !self.terminals.isRunning(id) { continue }
                if self.resolveAccountDialog(id) { return }
            }
        }
    }
}
