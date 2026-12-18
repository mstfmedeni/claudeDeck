import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct CodexAgentTests {
    private let base = "codex -c check_for_update_on_startup=false"

    @Test func freshStartNeverOffersAnUpdate() {
        #expect(TerminalAgent.codex.command() == base)
    }

    @Test func autoModeTrustsTheFolderForThisRunOnly() {
        let command = TerminalAgent.codex.command(options: TerminalAgentOptions().withDefaultMode, trustedFolder: "/Users/me/a.b/app")
        #expect(command == base + #" -c 'projects={"/Users/me/a.b/app"={trust_level="trusted"}}' --approve-for-me"#)
    }

    @Test func modesAndBypass() {
        #expect(TerminalAgent.codex.command(options: .init(mode: "plan")) == base + " -s read-only -a never")
        #expect(TerminalAgent.codex.command(options: .init(mode: TerminalAgentOptions.askMode)) == base + " -s read-only -a on-request")
        #expect(TerminalAgent.codex.command(options: .init(mode: "accept-edits")) == base + " -s workspace-write -a on-request")
        #expect(TerminalAgent.codex.command(options: .init(mode: "auto", skipPermissions: true))
            == base + " --dangerously-bypass-approvals-and-sandbox")
    }

    @Test func modelAndEffortMapToCodexLevels() {
        #expect(TerminalAgent.codex.command(options: .init(model: "gpt-5", effort: "max"))
            == base + #" -m gpt-5 -c 'model_reasoning_effort="xhigh"'"#)
        #expect(TerminalAgent.codex.command(options: .init(effort: "none")) == base + #" -c 'model_reasoning_effort="minimal"'"#)
    }

    @Test func resumeAndPrompt() {
        #expect(TerminalAgent.codex.command(resume: true) == "codex resume --last -c check_for_update_on_startup=false")
        #expect(TerminalAgent.codex.command(resume: true, conversationID: "abc") == "codex resume abc -c check_for_update_on_startup=false")
        let command = TerminalAgent.codex.command(promptFile: "/tmp/p.txt")
        #expect(command == base + " -- \"$(cat /tmp/p.txt; rm -f /tmp/p.txt)\"")
    }

    @Test func headlessExec() {
        #expect(TerminalAgent.codex.headlessArguments(prompt: "hi", options: .init(mode: "plan"))
            == ["exec", "--skip-git-repo-check", "--color", "never", "-c", "check_for_update_on_startup=false",
                "-s", "read-only", "-a", "never", "--", "hi"])
    }

    @Test func parsesNames() throws {
        #expect(try TerminalAgent.parse("codex").get() == .codex)
        #expect(try TerminalAgent.parse("GPT").get() == .codex)
        #expect(try TerminalAgent.parse("openai").get() == .codex)
    }

    @Test func titleSpinnerIsWorking() {
        let working = TerminalAgent.codex.titleReport("⠋ | Fix the build | app")
        #expect(working.state == .working)
        #expect(working.message == "Fix the build | app")
        // Spinner frames give the same message: the status doesn't churn.
        #expect(TerminalAgent.codex.titleReport("⠼ | Fix the build | app").message == working.message)
        let idle = TerminalAgent.codex.titleReport("Fix the build | app")
        #expect(idle.state == .idle)
        #expect(TerminalAgent.codex.titleReport("⠙ app").state == .working)
        let blocked = TerminalAgent.codex.titleReport("[ ! ] Action Required | Create made.txt | app")
        #expect(blocked.state == .blocked && blocked.kind == .permission)
        #expect(blocked.message == "Create made.txt | app")
        #expect(TerminalAgent.codex.titleReport("[ . ] Action Required | Create made.txt | app") == blocked)
        #expect(TerminalAgent.codex.statusFromTitle)
        #expect(!TerminalAgent.antigravity.statusFromTitle)
    }

    @Test func titleStatusFeedsTheTracker() {
        var monitor = ProgramStatusMonitor()
        let now = Date()
        _ = monitor.feed(Array("\u{1b}]133;C\u{07}".utf8), now: now) // the shell runs `codex`
        #expect(monitor.status?.state == .working)
        monitor.apply(TerminalAgent.codex.titleReport("app"), now: now)
        #expect(monitor.status == nil) // codex idle: its turn ended
        monitor.apply(TerminalAgent.codex.titleReport("⠋ app"), now: now)
        #expect(monitor.status?.state == .working)
        monitor.apply(TerminalAgent.codex.titleReport("app"), now: now)
        #expect(monitor.status == nil)
    }

    @Test func anIdleTitleBeforeTheAgentStartsDoesNotPinWorking() {
        var monitor = ProgramStatusMonitor()
        let now = Date()
        monitor.applyTitle(TerminalAgent.codex.titleReport("~/app"), now: now) // the shell's prompt title
        _ = monitor.feed(Array("\u{1b}]133;C\u{07}".utf8), now: now) // the shell runs `codex`
        #expect(monitor.status?.state == .working)
        monitor.applyTitle(TerminalAgent.codex.titleReport("app"), now: now) // codex, idle
        #expect(monitor.status == nil)
        monitor.applyTitle(TerminalAgent.codex.titleReport("⠋ app"), now: now)
        #expect(monitor.status?.state == .working)
        monitor.applyTitle(TerminalAgent.codex.titleReport("app"), now: now)
        #expect(monitor.status == nil)
    }

    @Test func settingsDefaultOnAndDecodeOldFiles() throws {
        let old = try JSONDecoder().decode(DeckSettings.self, from: Data("{}".utf8))
        #expect(old.allows(.antigravity) && old.allows(.codex))
        var settings = DeckSettings()
        settings.codexEnabled = false
        let round = try JSONDecoder().decode(DeckSettings.self, from: JSONEncoder().encode(settings))
        #expect(!round.allows(.codex) && round.allows(.antigravity))
    }

    @Test func usageParsesAFreePlan() throws {
        let json = #"{"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":4,"windowDurationMins":43200,"resetsAt":1800207142},"secondary":null,"planType":"free","rateLimitReachedType":null,"spendControlReached":false},"accountId":"x"}}"#
        let usage = try #require(CodexUsage.parse(Data(json.utf8)))
        #expect(usage.windows.count == 1)
        #expect(usage.windows[0].label == "30d")
        #expect(usage.longWindow?.usedPercent == 4)
        #expect(usage.shortWindow == nil)
        #expect(!usage.limited)
        #expect(usage.listLine() == "Codex (free): 30d 4%")
    }

    @Test func usageParsesTwoWindowsAndALimit() throws {
        let json = #"{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":40,"windowDurationMins":10080},"planType":"plus","rateLimitReachedType":"primary"}}"#
        let usage = try #require(CodexUsage.parse(Data(json.utf8)))
        #expect(usage.shortWindow?.label == "5h")
        #expect(usage.longWindow?.label == "week")
        #expect(usage.limited)
        #expect(usage.tightest?.usedPercent == 100)
    }
}

@Suite struct CodexRunScriptTests {
    /// Runs the real `claudedeck` script with a stand-in codex that prints its arguments.
    private func run(_ args: [String], stdin: String = "", off: [String] = []) throws -> (out: String, err: String, code: Int32) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "claudedeck"), fake = dir.appending(path: "codex"), agy = dir.appending(path: "agy")
        try SessionCLI.script.write(to: script, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nprintf '%s|' \"$@\"; printf 'cwd=%s' \"$(pwd -P)\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho agy\n".write(to: agy, atomically: true, encoding: .utf8)
        for file in [script, fake, agy] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        for name in off { try "off\n".write(to: dir.appending(path: "agent-off-\(name)"), atomically: true, encoding: .utf8) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path] + args
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "CLAUDEDECK_CODEX_PATH": fake.path,
                               "CLAUDEDECK_AGY_PATH": agy.path]
        let out = Pipe(), err = Pipe(), input = Pipe()
        process.standardOutput = out; process.standardError = err; process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8)); try input.fileHandleForWriting.close()
        process.waitUntilExit()
        return (String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), process.terminationStatus)
    }

    @Test func runPassesThePromptAndOptions() throws {
        let result = try run(["codex", "run", "--cwd", "/tmp", "--model", "gpt-5", "--effort", "high", "--prompt", "-"],
                             stdin: "fix it's \"this\"")
        #expect(result.code == 0, "\(result.err)")
        #expect(result.out == #"exec|--skip-git-repo-check|--color|never|-c|check_for_update_on_startup=false|-m|gpt-5|-c|model_reasoning_effort="high"|-s|workspace-write|--|fix it's "this"|cwd=/private/tmp"#)
        #expect(try run(["codex", "run", "--mode", "plan", "--prompt", "x"]).out.contains("|-s|read-only|--|x|"))
        #expect(try run(["codex", "run", "--prompt", "-x"]).out.contains("|--|-x|"))
    }

    @Test func runRefusesBadInput() throws {
        #expect(try run(["codex", "run"]).code == 2)
        #expect(try run(["codex", "run", "--prompt", "x", "--mode", "yolo"]).code == 2)
        #expect(try run(["codex", "run", "--prompt", "x", "--effort", "max"]).code == 2)
        #expect(try run(["codex", "nope"]).code == 2)
        #expect(try run(["codex", "status"]).out.hasPrefix("login|status|"))
    }

    @Test func turnedOffInSettingsIsRefused() throws {
        let codex = try run(["codex", "run", "--prompt", "x"], off: ["codex"])
        #expect(codex.code == 4)
        #expect(codex.err.contains("turned off"))
        #expect(try run(["agy", "usage"], off: ["antigravity"]).code == 4)
        #expect(try run(["agy", "usage"], off: ["codex"]).out == "agy\n")
    }
}

@Suite struct AgentReplyTests {
    let claude = UUID(), agent = UUID(), other = UUID()

    @Test func parentNamesTheStarter() {
        #expect(SessionCLI.target("parent", caller: agent, sessions: [claude, agent], parent: claude) == .found(claude))
        #expect(SessionCLI.target("PARENT", caller: agent, sessions: [claude, agent], parent: claude) == .found(claude))
        #expect(SessionCLI.target("parent", caller: agent, sessions: [claude, agent], parent: nil) == .unknown)
        #expect(SessionCLI.target("parent", caller: agent, sessions: [agent], parent: claude) == .unknown)
    }

    @Test func agentTerminalTypesIntoItsStarterOnly() {
        #expect(SessionCLI.delivery(caller: agent, target: claude, targetKind: .claude, targetOpenedBy: nil, besideCaller: false,
                                    mayTypeIntoClaude: false, callerAgentOf: claude) == .type)
        #expect(SessionCLI.delivery(caller: agent, target: other, targetKind: .claude, targetOpenedBy: nil, besideCaller: false,
                                    mayTypeIntoClaude: false, callerAgentOf: claude) == .note)
        #expect(SessionCLI.delivery(caller: agent, target: claude, targetKind: .claude, targetOpenedBy: nil, besideCaller: false,
                                    mayTypeIntoClaude: false) == .note)
    }
}

@Suite struct AgentQuotaInUseTests {
    @Test func unusedAccountsShowNoLimits() {
        let idle = CodexUsage(windows: [.init(usedPercent: 0, minutes: 43200, resetsAt: nil)], plan: "free", limited: false, fetchedAt: Date())
        let used = CodexUsage(windows: [.init(usedPercent: 4, minutes: 43200, resetsAt: nil)], plan: "free", limited: false, fetchedAt: Date())
        #expect(!idle.isInUse)
        #expect(used.isInUse)
        let fresh = AntigravityUsage(groups: [.init(name: "Gemini", buckets: [.init(id: "a", window: "5h", remaining: 1, resetsAt: nil)])], fetchedAt: Date())
        let spent = AntigravityUsage(groups: [.init(name: "Gemini", buckets: [.init(id: "a", window: "5h", remaining: 0.8, resetsAt: nil)])], fetchedAt: Date())
        #expect(!fresh.isInUse)
        #expect(spent.isInUse)
    }
}
