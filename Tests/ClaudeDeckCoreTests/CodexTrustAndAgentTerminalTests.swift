import Foundation
import Testing
@testable import ClaudeDeckCore

struct CodexTrustTests {
    @Test func addsTheFolderOnceAndKeepsTheRest() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-trust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "config.toml")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = "model = \"x\"\n\n[projects.\"/a\"]\ntrust_level = \"trusted\"\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(original.utf8), attributes: [.posixPermissions: 0o600])

        #expect(try CodexTrust.trust("/Users/me/My.Project", configURL: url))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix(original))
        #expect(text.contains("[projects.\"/Users/me/My.Project\"]\ntrust_level = \"trusted\"\n"))
        #expect(try !CodexTrust.trust("/Users/me/My.Project", configURL: url))
        #expect(try !CodexTrust.trust("/a", configURL: url))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["config.toml"])
    }

    @Test func keepsAnUntrustedAnswer() {
        let config = "[projects.\"/b\"]\ntrust_level = \"untrusted\"\n"
        #expect(CodexTrust.adding("/b", to: config) == nil)
    }

    @Test func createsAMissingFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-trust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "config.toml")
        #expect(try CodexTrust.trust("/c", configURL: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == "[projects.\"/c\"]\ntrust_level = \"trusted\"\n")
    }
}

struct OwnerAgentTerminalTests {
    let project = UUID(), other = UUID()

    func codex(openedBy: UUID? = nil, mayType: Bool? = nil) -> DeckSession {
        var s = DeckSession(projectID: project, name: "Codex", kind: .shell)
        s.agent = .codex
        s.openedBy = openedBy
        s.agentsMayType = mayType
        return s
    }

    @Test func projectAndCoordinatorSessionsMayType() {
        let target = codex()
        #expect(SessionCLI.isProjectAgentTerminal(target, callerProject: project, callerIsCoordinator: false))
        #expect(SessionCLI.isProjectAgentTerminal(target, callerProject: other, callerIsCoordinator: true))
        #expect(!SessionCLI.isProjectAgentTerminal(target, callerProject: other, callerIsCoordinator: false))
        #expect(!SessionCLI.isProjectAgentTerminal(target, callerProject: nil, callerIsCoordinator: true))
        let typed = SessionCLI.delivery(caller: UUID(), target: target.id, targetKind: .shell, targetOpenedBy: nil,
                                        besideCaller: false, mayTypeIntoClaude: false, projectAgentTerminal: true)
        #expect(typed == .type)
    }

    @Test func theOwnerCanCloseIt() {
        let target = codex(mayType: false)
        #expect(!target.openToProjectAgents)
        #expect(!SessionCLI.isProjectAgentTerminal(target, callerProject: project, callerIsCoordinator: true))
    }

    @Test func plainTerminalsStayClosed() {
        let shell = DeckSession(projectID: project, name: "zsh", kind: .shell)
        #expect(!shell.openToProjectAgents)
        #expect(!SessionCLI.isProjectAgentTerminal(shell, callerProject: project, callerIsCoordinator: true))
        let refused = SessionCLI.delivery(caller: UUID(), target: shell.id, targetKind: .shell, targetOpenedBy: nil,
                                          besideCaller: false, mayTypeIntoClaude: false)
        #expect(refused == .refuse("not_yours"))
        // A terminal a session opened follows the old rule (its opener).
        #expect(!codex(openedBy: UUID()).openToProjectAgents)
    }

    @Test func itsAnswerReachesClaude() {
        let answer = SessionCLI.delivery(caller: UUID(), target: UUID(), targetKind: .claude, targetOpenedBy: nil,
                                         besideCaller: false, mayTypeIntoClaude: false, projectAgentReply: true)
        #expect(answer == .type)
        let note = SessionCLI.delivery(caller: UUID(), target: UUID(), targetKind: .claude, targetOpenedBy: nil,
                                       besideCaller: false, mayTypeIntoClaude: false)
        #expect(note == .note)
    }

    @Test func theSwitchSurvivesSaving() throws {
        let data = try JSONEncoder().encode(codex(mayType: false))
        #expect(try JSONDecoder().decode(DeckSession.self, from: data).agentsMayType == false)
    }
}

struct QueueAllTests {
    @Test func sendAllJoinsEveryMessageInOrderAndEmptiesTheQueue() {
        let queue = [QueuedPrompt(text: "one"), QueuedPrompt(text: "two"), QueuedPrompt(text: "three")]
        let result = queue.applying(.sendAll, to: UUID())
        #expect(result.queue.isEmpty)
        #expect(result.sent?.text == "one\n\ntwo\n\nthree")
        #expect([QueuedPrompt]().applying(.sendAll, to: UUID()).sent == nil)
    }

    @Test func removeAllEmptiesTheQueueAndSendsNothing() {
        let result = [QueuedPrompt(text: "one"), QueuedPrompt(text: "two")].applying(.removeAll, to: UUID())
        #expect(result.queue.isEmpty)
        #expect(result.sent == nil)
    }

    @Test func theNewActionsRoundTrip() throws {
        for action in [QueueAction.sendAll, .removeAll] {
            let data = try JSONEncoder().encode(action)
            #expect(try JSONDecoder().decode(QueueAction.self, from: data) == action)
        }
    }
}

@Suite struct QueueSendBlockTests {
    private func block(running: Bool = true, starting: Bool = false, prompt: Bool = false, compacting: Bool = false, moving: Bool = false) -> QueueSendBlock? {
        QueueSendBlock.of(running: running, starting: starting, promptOnScreen: prompt, compacting: compacting, movingAccount: moving)
    }

    @Test func aSessionThatIsJustStartingTakesNoQueue() { #expect(block(starting: true) == .starting) }
    @Test func aCompactingSessionTakesNoQueue() { #expect(block(compacting: true) == .compacting) }
    @Test func aSessionMovingAccountsTakesNoQueue() { #expect(block(moving: true) == .movingAccount) }
    @Test func anIdleRunningSessionTakesTheQueue() { #expect(block() == nil) }
    @Test func aSendStillBeingCheckedHoldsTheQueue() {
        #expect(QueueSendBlock.of(running: true, starting: false, promptOnScreen: false, compacting: false, confirmingSend: true, movingAccount: false) == .confirmingSend)
    }

    /// Starting, compacting, moving accounts: Send All / Send Now leave the queue as it was (the
    /// app returns before applying, typing or marking anything delivered); remove and edit still work.
    @Test func blockedSendsLeaveTheQueueAlone() {
        for block in [QueueSendBlock.starting, .compacting, .movingAccount, .confirmingSend] {
            #expect(!QueueSendBlock.allows(.sendAll, while: block))
            #expect(!QueueSendBlock.allows(.sendNow, while: block))
            #expect(QueueSendBlock.allows(.remove, while: block))
            #expect(QueueSendBlock.allows(.removeAll, while: block))
        }
        #expect(QueueSendBlock.allows(.sendAll, while: nil))
    }

    @Test func notRunningWinsOverEverything() {
        #expect(block(running: false, starting: true, prompt: true, compacting: true, moving: true) == .notRunning)
        #expect(block(starting: true, prompt: true) == .starting)
    }
}
