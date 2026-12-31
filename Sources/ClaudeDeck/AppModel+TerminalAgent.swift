import ClaudeDeckCore
import Foundation

/// Terminals that run a coding agent CLI other than Claude, e.g. Antigravity (`agy`).
/// See TerminalAgent.swift and docs/antigravity-plan.md.
extension AppModel {
    /// Where first prompts wait for the agent's shell to read them (removed once read).
    var agentPromptDirectory: URL { DeckDataStore.default().url.deletingLastPathComponent().appending(path: "agent-prompts") }

    /// The command typed into an agent terminal's shell. A restart continues the folder's latest
    /// conversation (or the one recorded), unless another terminal of the same agent already runs
    /// in that folder: "latest" could then be that one's.
    func agentCommand(for session: DeckSession, agent: TerminalAgent, resume: Bool, cwd: String) -> String {
        let prompt = pendingAgentPrompts.removeValue(forKey: session.id)
        let promptFile = prompt.flatMap { writeAgentPrompt($0, for: session.id) }
        let sibling = deck.sessions.contains { other in
            other.id != session.id && other.terminalAgent == agent && terminals.isRunning(other.id)
                && (other.workingDirectory ?? deck.project(other.projectID)?.path) == cwd
        }
        let continues = resume && promptFile == nil && !sibling
        if agent == .codex {
            do {
                if try CodexTrust.trust(cwd) { logAgent("ClaudeDeck", inbound: false, "Codex: \(cwd) saved as trusted in ~/.codex/config.toml") }
            } catch {
                logAgent("ClaudeDeck", inbound: false, "Codex: couldn't save the folder's trust: \(error.localizedDescription)", ok: false)
            }
        }
        // Auto mode unless the session chose otherwise; the folder is trusted for this run.
        return agent.command(options: (session.agentOptions ?? .init()).withDefaultMode, resume: continues,
                             conversationID: continues ? session.agentConversationID : nil, promptFile: promptFile,
                             executablePath: agent.executableOverride, trustedFolder: cwd)
    }

    private func writeAgentPrompt(_ prompt: String, for id: UUID) -> String? {
        let folder = agentPromptDirectory
        let file = folder.appending(path: "\(id.uuidString).txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(prompt.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return file.path
        } catch {
            logAgent("ClaudeDeck", inbound: false, "couldn't write the agent prompt: \(error.localizedDescription)", ok: false)
            return nil
        }
    }

    /// A new agent terminal in the project folder, started at once.
    @discardableResult
    func newAgentSession(in projectID: UUID, agent: TerminalAgent, name: String? = nil, options: TerminalAgentOptions? = nil,
                         prompt: String? = nil, startedBy: UUID? = nil, select: Bool = true) -> UUID? {
        var created: DeckSession?
        mutate(userInitiated: startedBy == nil) { deck in
            created = deck.addAgentSession(to: projectID, agent: agent, name: name, options: options)
            // The session that started it may type into it and read it, like a terminal it opened.
            if let startedBy, let id = created?.id {
                deck.updateSession(id) {
                    $0.openedBy = startedBy
                    $0.startedBy = startedBy
                }
            }
        }
        guard let session = created else { return nil }
        if let prompt, !prompt.isEmpty { pendingAgentPrompts[session.id] = prompt }
        launch(session.id, resume: false)
        if select { selectedSessionID = session.id }
        return session.id
    }

    func newAgentInSelectedProject(_ agent: TerminalAgent) {
        if let projectID = selectedProjectID ?? deck.projects.first?.id { newAgentSession(in: projectID, agent: agent) }
    }

    /// Whether the agent may be started here: on in Settings and installed.
    func agentAvailable(_ agent: TerminalAgent) -> Bool {
        deck.settings.allows(agent) && installedAgents.contains(agent)
    }

    /// Looks the agent CLIs up (the login shell for npm installs), then starts or stops the quota
    /// pollers and writes the script's off markers to match Settings.
    func refreshAgentInstalls() {
        writeAgentMarkers()
        Task {
            let found = await Task.detached {
                Set(TerminalAgent.allCases.filter { $0.locate() != nil })
            }.value
            installedAgents = found
            syncAgentMonitors()
            // The phones' New Session menus and quota rows follow (both monitors publish the snapshot).
            antigravityUsage.onChange?()
        }
    }

    /// Settings › Coding Agents.
    func setAgentEnabled(_ agent: TerminalAgent, _ on: Bool) {
        mutate { deck in
            switch agent {
            case .antigravity: deck.settings.antigravityEnabled = on
            case .codex: deck.settings.codexEnabled = on
            }
        }
        refreshAgentInstalls()
    }

    private func syncAgentMonitors() {
        if agentAvailable(.antigravity) { antigravityUsage.start() } else { antigravityUsage.stop() }
        if agentAvailable(.codex) {
            codexUsage.start()
            refreshCodexAccount()
        } else {
            codexUsage.stop()
        }
    }

    /// The `claudedeck` script runs `agy run` / `codex run` itself: a file next to it says the
    /// agent is turned off (removed when it's on).
    private func writeAgentMarkers() {
        let folder = cliScriptURL.deletingLastPathComponent()
        for agent in TerminalAgent.allCases {
            let marker = folder.appending(path: agent.disabledMarkerName)
            if deck.settings.allows(agent) {
                try? FileManager.default.removeItem(at: marker)
            } else {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? Data("off\n".utf8).write(to: marker, options: .atomic)
            }
        }
    }

    // MARK: Codex account

    /// Reads `codex login status` (never auth.json).
    func refreshCodexAccount() {
        Task {
            let text = await Task.detached { () -> String? in
                guard let codex = TerminalAgent.codex.locate() else { return nil }
                return Self.runQuiet(codex, ["login", "status"])
            }.value
            codexAccountStatus = text ?? String(localized: "Not signed in")
        }
    }

    /// A terminal in the selected project running `codex login` (the browser sign-in); the account
    /// row refreshes when it ends.
    func signInToCodex() {
        guard let projectID = selectedProjectID ?? deck.projects.first?.id else { return }
        var created: DeckSession?
        mutate { deck in
            created = deck.addSession(to: projectID, kind: .shell, name: String(localized: "Codex Sign In"))
            if let id = created?.id { deck.updateSession(id) { $0.startupCommand = "codex login" } }
        }
        guard let id = created?.id else { return }
        launch(id, resume: false)
        selectedSessionID = id
    }

    func signOutOfCodex() {
        Task {
            _ = await Task.detached { () -> String? in
                guard let codex = TerminalAgent.codex.locate() else { return nil }
                return Self.runQuiet(codex, ["logout"])
            }.value
            refreshCodexAccount()
            codexUsage.refresh()
        }
    }

    /// Runs a short CLI command; its first output line (stdout or stderr), or nil if it hung.
    nonisolated static func runQuiet(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // npm's codex is a node script: node must be on PATH.
        env["PATH"] = URL(fileURLWithPath: executable).deletingLastPathComponent().path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: claudedeck new --agent

extension AppModel {
    /// `claudedeck new --agent antigravity`: an agent terminal the caller may send to, wait for
    /// and capture. Counts toward the caller's start rate and the running cap like a Claude start.
    func cliNewAgentSession(_ caller: UUID, agent: TerminalAgent, project: Project, name: String, prompt: String,
                            form: [String: String], json: Bool) -> AgentHTTPResponse {
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        let options: TerminalAgentOptions
        switch SessionCLI.agentOptions(form) {
        case .failure(let refusal): return refusal.response
        case .success(let given): options = given
        }
        if options.skipPermissions, let refusal = cliLaunchRefusal(ClaudeLaunchOptions(permissionMode: "bypassPermissions")) {
            return refusal.response
        }
        if let refusal = SessionCLI.admitStart(caller: caller, runningStarted: cliRunningStarted, cap: deck.settings.maxStartedSessions, book: &cli) {
            logAgent(callerName, inbound: true, "claudedeck new --agent \(agent.cliName) · \(project.name): refused (rate limit or cap)", ok: false)
            return refusal
        }
        let focused = selectedSessionID
        guard let id = newAgentSession(in: project.id, agent: agent, name: name.isEmpty ? nil : String(name.prefix(80)),
                                       options: options, prompt: prompt, startedBy: caller, select: false) else {
            return SessionCLI.failure(409, "not_started", exit: .failed)
        }
        selectedSessionID = focused
        if !prompt.isEmpty { cli.sentAt[id] = Date() }
        let session = deck.session(id)
        logAgent(callerName, inbound: true, "claudedeck new --agent \(agent.cliName) · \(session?.name ?? project.name)")
        queueStartNotice(caller, String(localized: "Started \(agent.displayName) in \(project.name)"))
        let info = SessionCLIStarted(id: id, name: session?.name ?? "", projectId: project.id, project: project.name, worktree: nil)
        return SessionCLI.answer(200, info, text: id.uuidString, exit: .ok, json: json)
    }
}

extension AppModel {
    /// An agent's quota as the sidebar, the phone and `account list` show it: only once the
    /// account is in use (some quota used, or a session of that agent in the deck). A signed-in
    /// account nobody uses here shows no limits.
    var shownAntigravityUsage: AntigravityUsage? {
        antigravityUsage.usage.flatMap { $0.isInUse || hasSession(of: .antigravity) ? $0 : nil }
    }

    var shownCodexUsage: CodexUsage? {
        codexUsage.usage.flatMap { $0.isInUse || hasSession(of: .codex) ? $0 : nil }
    }

    private func hasSession(of agent: TerminalAgent) -> Bool {
        deck.sessions.contains { $0.terminalAgent == agent }
    }
}
