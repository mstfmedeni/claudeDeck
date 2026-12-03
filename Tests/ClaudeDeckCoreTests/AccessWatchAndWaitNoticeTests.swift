import Foundation
import Testing
@testable import ClaudeDeckCore

struct PtydAccessWatchTests {
    @Test func restartsAtOnceWhenNoClaudeIsWorking() {
        #expect(PtydAccessWatch.decide(autoRestart: true, lostFor: 0, claudeWorking: false, lastRestart: nil) == .restart)
    }

    @Test func givesWorkingSessionsAMinute() {
        #expect(PtydAccessWatch.decide(autoRestart: true, lostFor: 10, claudeWorking: true, lastRestart: nil) == .wait)
        #expect(PtydAccessWatch.decide(autoRestart: true, lostFor: 60, claudeWorking: true, lastRestart: nil) == .restart)
    }

    @Test func restartsAtMostHourlyThenTellsTheOwner() {
        #expect(PtydAccessWatch.decide(autoRestart: true, lostFor: 0, claudeWorking: false, lastRestart: 120) == .tellOwner)
        #expect(PtydAccessWatch.decide(autoRestart: true, lostFor: 0, claudeWorking: false, lastRestart: 3_700) == .restart)
    }

    @Test func settingOffOnlyTellsTheOwner() {
        #expect(PtydAccessWatch.decide(autoRestart: false, lostFor: 500, claudeWorking: false, lastRestart: nil) == .tellOwner)
    }
}

struct WaitSettledTextTests {
    @Test func namesTheWaitAndTheSettledRef() {
        let text = OwnerInbox.waitSettledText(id: "w_0123456789", text: "Telnyx balance", ref: "m_abcdef0123")
        #expect(text.hasPrefix("[Owner marked w_0123456789 done: Telnyx balance]\n"))
        #expect(text.contains("settled m_abcdef0123"))
        #expect(text.contains("claudedeck inbox get m_abcdef0123"))
    }

    @Test func pointsDecisionsToDecisionGet() {
        let text = OwnerInbox.waitSettledText(id: "w_0123456789", text: "x", ref: "d_abcdef0123")
        #expect(text.contains("claudedeck decision get d_abcdef0123"))
    }
}

struct ReplySettlesNoteTests {
    @Test func saysTheMessageIsDone() {
        let note = OwnerInbox.replySettlesNote(id: "m_0123456789")
        #expect(note.contains("settles m_0123456789"))
        #expect(note.contains("marked done"))
    }
}

struct LoggedInAccountIDTests {
    @Test func readsTheAccountUuid() {
        let config: [String: Any] = ["oauthAccount": ["accountUuid": "c355f45b-1", "emailAddress": "a@b.c"]]
        #expect(ClaudeAccounts.loggedInAccountID(config) == "c355f45b-1")
    }

    @Test func nilWhenNobodyIsLoggedIn() {
        #expect(ClaudeAccounts.loggedInAccountID(nil) == nil)
        #expect(ClaudeAccounts.loggedInAccountID(["oauthAccount": ["accountUuid": " "]]) == nil)
    }
}
