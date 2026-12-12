import Foundation
import Testing
@testable import ClaudeDeckCore

/// A start that found no `claude` (exit 127 while the CLI updates itself) is tried again, and a
/// session that never started can be "resumed" by starting it afresh.
@Suite struct MissingClaudeRetryTests {
    @Test func recognisesCommandNotFound() {
        #expect(MissingClaudeRetry.isCommandNotFound(waitStatus: 127 << 8))
        #expect(MissingClaudeRetry.isCommandNotFound(waitStatus: 126 << 8))
        #expect(!MissingClaudeRetry.isCommandNotFound(waitStatus: 0))
        #expect(!MissingClaudeRetry.isCommandNotFound(waitStatus: 1 << 8))
        // Killed by a signal, not an exit code.
        #expect(!MissingClaudeRetry.isCommandNotFound(waitStatus: 9))
    }

    @Test func helperExitBecomesWaitStatus() {
        #expect(MissingClaudeRetry.waitStatus(code: 127, signal: nil) == 127 << 8)
        #expect(MissingClaudeRetry.waitStatus(code: nil, signal: 15) == 15)
        #expect(MissingClaudeRetry.waitStatus(code: nil, signal: nil) == nil)
        // The CLI's exit code reads the same from the helper as from a local terminal.
        let status = MissingClaudeRetry.waitStatus(code: 3, signal: nil)!
        #expect(SessionCLI.exitCode(waitStatus: status) == 3)
        #expect(SessionCLI.exitCode(waitStatus: MissingClaudeRetry.waitStatus(code: nil, signal: 9)!) == 137)
        #expect(MissingClaudeRetry.isCommandNotFound(waitStatus: MissingClaudeRetry.waitStatus(code: 127, signal: nil)!))
    }

    @Test func retriesOnlyQuickFailuresAFewTimes() {
        #expect(MissingClaudeRetry.delay(attempt: 0, ranFor: 2) == MissingClaudeRetry.delays[0])
        #expect(MissingClaudeRetry.delay(attempt: MissingClaudeRetry.delays.count - 1, ranFor: 2) != nil)
        #expect(MissingClaudeRetry.delay(attempt: MissingClaudeRetry.delays.count, ranFor: 2) == nil)
        #expect(MissingClaudeRetry.delay(attempt: 0, ranFor: MissingClaudeRetry.window + 1) == nil)
    }

    @Test func neverStartedSessionCanBeStartedAgain() throws {
        var deck = DeckData()
        let project = deck.addProject(path: "/tmp/app")
        let added = deck.addSession(to: project.id); let session = try #require(added)
        #expect(deck.resumableID(for: session.id) == nil)
        #expect(deck.neverStarted(session.id))
        #expect(deck.canResumeOrStart(session.id))
        // Once Claude reported its conversation, only a real resume counts.
        deck.updateSession(session.id) { $0.claudeSessionID = "abc" }
        #expect(!deck.neverStarted(session.id))
        #expect(!deck.canResumeOrStart(session.id))
    }
}
