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

    /// Whether `agy` is installed where Homebrew or its installer put it (or a stand-in is set).
    var antigravityInstalled: Bool {
        [TerminalAgent.antigravity.executableOverride, "/opt/homebrew/bin/agy", "/usr/local/bin/agy", NSHomeDirectory() + "/.local/bin/agy"]
            .compactMap { $0 }
            .contains { FileManager.default.isExecutableFile(atPath: $0) }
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
