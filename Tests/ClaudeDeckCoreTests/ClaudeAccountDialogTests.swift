import Foundation
import Testing
@testable import ClaudeDeckCore

/// Claude Code's "This session belongs to another account" dialog after a resume on another
/// account, and the resume rules for a session that stopped on the usage limit.
@Suite struct ClaudeAccountDialogTests {
    /// As captured from a session resumed on another account (Claude Code 2.1.341).
    static let screen = [
        "  ✻ Cooked for 3m 19s · done 3:37 AM",
        "▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔",
        "  This session belongs to another account",
        "",
        "  Started as    another account",
        "  Logged in as  someone@example.com",
        "",
        "  ❯ Exit Claude Code",
        "    Change login",
        "    Copy to someone@example.com and continue",
        "",
        "",
        "  enter to confirm · esc to exit",
    ]

    @Test func recognizesTheDialog() {
        #expect(ClaudeAccountDialog.shows(Self.screen))
        // The conversation merely mentioning it is no dialog.
        #expect(!ClaudeAccountDialog.shows(["  This session belongs to another account, said the log", "❯ "]))
        #expect(!ClaudeAccountDialog.shows([]))
    }

    @Test func movesFromExitToCopyThenReturn() {
        #expect(ClaudeAccountDialog.copyKeys(Self.screen, applicationCursor: false) == ["\u{1B}[B", "\u{1B}[B", "\r"])
        #expect(ClaudeAccountDialog.copyKeys(Self.screen, applicationCursor: true) == ["\u{1B}OB", "\u{1B}OB", "\r"])
        // Pointer already on "Change login": one Down.
        var moved = Self.screen
        moved[7] = "    Exit Claude Code"
        moved[8] = "  ❯ Change login"
        #expect(ClaudeAccountDialog.copyKeys(moved, applicationCursor: false) == ["\u{1B}[B", "\r"])
        // Already on Copy: just Return.
        moved[8] = "    Change login"
        moved[9] = "  ❯ Copy to someone@example.com and continue"
        #expect(ClaudeAccountDialog.copyKeys(moved, applicationCursor: false) == ["\r"])
        #expect(ClaudeAccountDialog.copyKeys(["❯ "], applicationCursor: false) == nil)
    }

    @Test func numberedRowsReadTheSame() {
        let numbered = ["This session belongs to another account", "❯ 1. Exit Claude Code", "  2. Change login",
                        "  3. Copy to a@b.c and continue"]
        #expect(ClaudeAccountDialog.copyKeys(numbered, applicationCursor: false) == ["\u{1B}[B", "\u{1B}[B", "\r"])
    }

    /// The confirmation "Copy to … and continue" opens, as captured from Tagio (Claude Code 2.1.341).
    static let confirm = [
        "✻ Cooked for 3m 19s · done Friday 3:37 AM",
        "▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔",
        "  Copy this session to someone@example.com?",
        "",
        "  Continuing this conversation in a new account shares its history,",
        "  including the files that Claude read, with that account.",
        "",
        "    Continue",
        "  ❯ Go Back",
        "",
        "",
        "  enter to confirm · esc to cancel",
    ]

    @Test func confirmationPicksContinue() {
        #expect(ClaudeAccountDialog.shows(Self.confirm))
        let answer = ClaudeAccountDialog.answer(Self.confirm, applicationCursor: false)
        #expect(answer?.kind == .confirmCopy)
        // Go Back is preselected, below Continue: one Up, then Return.
        #expect(answer?.keys == ["\u{1B}[A", "\r"])
        #expect(ClaudeAccountDialog.copyKeys(Self.confirm, applicationCursor: true) == ["\u{1B}OA", "\r"])
        // Pointer already on Continue: just Return.
        var moved = Self.confirm
        moved[7] = "  ❯ Continue"
        moved[8] = "    Go Back"
        #expect(ClaudeAccountDialog.copyKeys(moved, applicationCursor: false) == ["\r"])
        // No pointer captured (a partial redraw): it opens on Go Back, so still Up first.
        var bare = Self.confirm
        bare[8] = "    Go Back"
        #expect(ClaudeAccountDialog.copyKeys(bare, applicationCursor: false) == ["\u{1B}[A", "\r"])
        // Without its Go Back row it isn't the confirmation.
        var noBack = Self.confirm
        noBack[8] = ""
        #expect(!ClaudeAccountDialog.shows(noBack))
        // The first dialog still reads as the first one.
        #expect(ClaudeAccountDialog.answer(Self.screen, applicationCursor: false)?.kind == .belongsToAnother)
        // The conversation quoting the title is no dialog.
        #expect(!ClaudeAccountDialog.shows(["  Copy this session to a@b.c? asked the TUI", "❯ "]))
    }

    @Test func theLowerDialogWins() {
        // Leftovers of the first dialog above the confirmation: the confirmation is the live one.
        let both = Self.screen + Self.confirm
        #expect(ClaudeAccountDialog.answer(both, applicationCursor: false, window: 60)?.kind == .confirmCopy)
    }

    // MARK: Stopped on the usage limit

    @Test func aLimitStoppedSessionResumesForAMessage() {
        func check(_ stopper: SessionStopper?, limit: Bool) -> SessionCLI.AutoResumeCheck {
            SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: stopper, resumable: true,
                                  stoppedOnLimit: limit)
        }
        #expect(check(.exited, limit: true) == .resume)
        #expect(check(nil, limit: true) == .resume)
        #expect(check(.exited, limit: false) == .notAgentClosed)
        // The owner's Stop still wins.
        #expect(check(.owner, limit: true) == .notAgentClosed)
        #expect(SessionCLI.autoResume(enabled: false, kind: .claude, running: false, stoppedBy: .exited, resumable: true,
                                      stoppedOnLimit: true) == .off)
    }

    @Test func anySessionMaySendToALimitStoppedOne() {
        let caller = UUID(), target = UUID()
        func may(limit: Bool, typing: Bool = true, listed: Bool = true, start: Bool = true) -> Bool {
            SessionCLI.sendMayResume(caller: caller, callerOpenedBy: nil, target: target, startedBy: [:],
                                     startSetting: start, mayTypeIntoClaude: typing, targetListed: listed,
                                     targetStoppedOnLimit: limit)
        }
        #expect(may(limit: true))
        #expect(!may(limit: false))
        #expect(!may(limit: true, typing: false))
        #expect(!may(limit: true, listed: false))
        #expect(!may(limit: true, start: false))
    }
}
