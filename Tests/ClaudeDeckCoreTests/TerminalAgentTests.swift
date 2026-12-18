import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct TerminalAgentTests {
    @Test func commandForAFreshStart() {
        #expect(TerminalAgent.antigravity.command() == "agy")
        let options = TerminalAgentOptions(model: "gemini-3-pro", effort: "high", mode: "accept-edits")
        #expect(TerminalAgent.antigravity.command(options: options)
            == "agy --model gemini-3-pro --effort high --mode accept-edits")
        #expect(TerminalAgent.antigravity.command(options: .init(skipPermissions: true)) == "agy --dangerously-skip-permissions")
    }

    @Test func resumeUsesTheConversationOrTheLatest() {
        #expect(TerminalAgent.antigravity.command(resume: true) == "agy --continue")
        #expect(TerminalAgent.antigravity.command(resume: true, conversationID: "abc-123") == "agy --conversation abc-123")
    }

    @Test func promptIsReadFromAFileAndRemoved() {
        let command = TerminalAgent.antigravity.command(promptFile: "/Users/me/Library/Application Support/ClaudeDeck/agent-prompts/x.txt")
        let file = "'/Users/me/Library/Application Support/ClaudeDeck/agent-prompts/x.txt'"
        #expect(command == "agy -i \"$(cat \(file); rm -f \(file))\"")
    }

    @Test func quoting() {
        #expect(TerminalAgent.quote("plain-word_1.2") == "plain-word_1.2")
        #expect(TerminalAgent.quote("it's") == "'it'\\''s'")
        #expect(TerminalAgent.quote("a b") == "'a b'")
        #expect(TerminalAgent.quote("") == "''")
        #expect(TerminalAgent.quote("$(rm -rf ~)") == "'$(rm -rf ~)'")
    }

    @Test func headlessArguments() {
        let args = TerminalAgent.antigravity.headlessArguments(prompt: "hi", options: .init(model: "m"), timeoutSeconds: 60)
        #expect(args == ["-p", "hi", "--output-format", "text", "--model", "m", "--print-timeout", "60s"])
    }

    @Test func parsesAgentNames() throws {
        #expect(try TerminalAgent.parse("").get() == nil)
        #expect(try TerminalAgent.parse("claude").get() == nil)
        #expect(try TerminalAgent.parse("Antigravity").get() == .antigravity)
        #expect(try TerminalAgent.parse("agy").get() == .antigravity)
        #expect(try TerminalAgent.parse("codex").get() == .codex)
        if case .success = TerminalAgent.parse("cursor") { Issue.record("cursor is not an agent") }
    }

    @Test func agentOptionsFromTheForm() throws {
        let options = try SessionCLI.agentOptions(["permission_mode": "acceptEdits", "model": "gemini-3-pro", "effort": "max"]).get()
        #expect(options == TerminalAgentOptions(model: "gemini-3-pro", effort: "max", mode: "accept-edits"))
        #expect(try SessionCLI.agentOptions(["permission_mode": "bypassPermissions"]).get().skipPermissions)
        #expect(try SessionCLI.agentOptions(["permission_mode": "default"]).get().mode == TerminalAgentOptions.askMode)
        if case .success = SessionCLI.agentOptions(["allow": "Bash(*)"]) { Issue.record("allow is Claude only") }
        if case .success = SessionCLI.agentOptions(["permission_mode": "yolo"]) { Issue.record("unknown mode") }
    }

    @Test func storedAsATerminalThatOlderVersionsRead() throws {
        var deck = DeckData()
        let project = deck.addProject(path: "/tmp/demo")
        let added = deck.addAgentSession(to: project.id, agent: .antigravity, options: .init(model: "m"))
        let session = try #require(added)
        #expect(session.kind == .shell)
        #expect(session.name == "demo · Antigravity")
        #expect(deck.addAgentSession(to: project.id, agent: .antigravity)?.name == "demo · Antigravity 2")
        #expect(deck.showsProgramStatus(session.id))

        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(DeckSession.self, from: data)
        #expect(decoded.terminalAgent == .antigravity)
        #expect(decoded.agentOptions?.model == "m")
        #expect(decoded.cliKind == "antigravity")

        // A newer version's agent this one doesn't know: still a plain terminal, not a decode failure.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["agent"] = "some-future-agent"
        let future = try JSONDecoder().decode(DeckSession.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(future.terminalAgent == nil)
        #expect(future.kind == .shell)
        #expect(future.cliKind == "terminal")
    }

    @Test func waitFollowsTheAgentsOwnStatus() {
        let now = Date()
        let old = now.addingTimeInterval(-60)
        func status(_ state: ProgramStatus.State) -> ProgramStatus { ProgramStatus(state: state, since: old) }
        #expect(SessionCLI.agentProgress(running: false, program: nil, launchedAt: old, sentAt: nil, processExit: nil, now: now) == .stopped)
        #expect(SessionCLI.agentProgress(running: true, program: nil, launchedAt: now, sentAt: nil, processExit: nil, now: now) == .running)
        #expect(SessionCLI.agentProgress(running: true, program: nil, launchedAt: old, sentAt: nil, processExit: nil, now: now) == .finished(nil))
        #expect(SessionCLI.agentProgress(running: true, program: status(.working), launchedAt: old, sentAt: nil, processExit: nil, now: now) == .running)
        #expect(SessionCLI.agentProgress(running: true, program: status(.blocked), launchedAt: old, sentAt: nil, processExit: nil, now: now)
            == .blocked(SessionCLI.blockedState))
        #expect(SessionCLI.agentProgress(running: true, program: status(.finished), launchedAt: old, sentAt: nil, processExit: nil, now: now) == .finished(nil))
        // A message sent a moment ago: still the previous turn's "done" on screen, but working.
        #expect(SessionCLI.agentProgress(running: true, program: status(.finished), launchedAt: old, sentAt: now, processExit: nil, now: now) == .running)
        #expect(SessionCLI.agentProgress(running: true, program: status(.failed), launchedAt: old, sentAt: nil, processExit: nil, now: now) == .failed(1))
    }
}

@Suite struct AgyRunScriptTests {
    /// Runs the real `claudedeck` script with a stand-in agy that prints its arguments.
    private func run(_ args: [String], stdin: String = "") throws -> (out: String, err: String, code: Int32) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "agy-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "claudedeck"), fake = dir.appending(path: "agy")
        try SessionCLI.script.write(to: script, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nprintf '%s|' \"$@\"; printf 'osc=%s cwd=%s' \"$AGY_CLI_OSC7501\" \"$(pwd -P)\"\n".write(to: fake, atomically: true, encoding: .utf8)
        for file in [script, fake] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path] + args
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "CLAUDEDECK_AGY_PATH": fake.path]
        let out = Pipe(), err = Pipe(), input = Pipe()
        process.standardOutput = out; process.standardError = err; process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8)); try input.fileHandleForWriting.close()
        process.waitUntilExit()
        return (String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), process.terminationStatus)
    }

    @Test func runPassesThePromptAndOptions() throws {
        let tmp = "/private/tmp"
        let result = try run(["agy", "run", "--cwd", "/tmp", "--model", "gemini-4-neon-high", "--timeout", "90", "--prompt", "-"],
                             stdin: "describe it's \"this\"")
        #expect(result.code == 0, "\(result.err)")
        #expect(result.out == "-p|describe it's \"this\"|--print-timeout|90s|--model|gemini-4-neon-high|--mode|auto|--output-format|text|osc=off cwd=\(tmp)")
    }

    @Test func runRefusesBadInput() throws {
        #expect(try run(["agy", "run"]).code == 2)
        #expect(try run(["agy", "run", "--prompt", "x", "--mode", "yolo"]).code == 2)
        #expect(try run(["agy", "run", "--prompt", "x", "--timeout", "1m"]).code == 2)
        #expect(try run(["agy", "nope"]).code == 2)
        #expect(try run(["agy", "usage", "--json"]).out.hasPrefix("usage|--json|"))
    }

    @Test func autoModeByDefaultAndTheFolderTrusted() {
        #expect(TerminalAgentOptions().withDefaultMode.mode == "auto")
        #expect(TerminalAgentOptions(mode: "plan").withDefaultMode.mode == "plan")
        #expect(TerminalAgentOptions(skipPermissions: true).withDefaultMode.mode == nil)
        let ask = TerminalAgentOptions(mode: TerminalAgentOptions.askMode).withDefaultMode
        #expect(TerminalAgent.antigravity.command(options: ask) == "agy")
        #expect(TerminalAgent.antigravity.command(options: TerminalAgentOptions().withDefaultMode, trustedFolder: "/Users/me/My App")
            == #"agy --mode auto --settings '{"trustedWorkspaces":["/Users/me/My App"]}'"#)
        if case .success(let options) = SessionCLI.agentOptions(["permission_mode": "default"]) {
            #expect(options.mode == TerminalAgentOptions.askMode)
        } else { Issue.record("default refused") }
    }
}
