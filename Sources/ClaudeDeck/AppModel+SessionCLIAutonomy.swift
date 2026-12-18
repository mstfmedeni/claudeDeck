import AppKit
import ClaudeDeckCore
import Foundation

/// `claudedeck projects`, `project add`, `new` and `server …` (SessionCLIAutonomy.swift,
/// ServerPlanCLI.swift). Each needs its own setting under Settings › Agents › Command-line tool
/// (off by default); a terminal another session opened never has the scopes.
extension AppModel {
    // MARK: Projects

    private func cliProjectInfo(_ project: Project, existing: Bool? = nil) -> SessionCLIProject {
        SessionCLIProject(id: project.id, name: project.name, path: project.path,
                          group: project.groupID.flatMap { id in deck.groups.first { $0.id == id }?.name },
                          sessions: deck.sessions(in: project.id).count, existing: existing, shared: project.isShared)
    }

    func cliProjects(json: Bool) -> AgentHTTPResponse {
        let infos = deck.projects.map { cliProjectInfo($0) }
        return SessionCLI.answer(200, infos, text: SessionCLI.projectsText(infos), exit: .ok, json: json)
    }

    /// Folders `--create` may make: the user's home (in the demo, its own folder too).
    private var cliCreateRoots: [String] {
        var roots = [FileManager.default.homeDirectoryForCurrentUser.path]
        if Self.isDemo { roots.append(DeckDataStore.default().url.deletingLastPathComponent().deletingLastPathComponent().path) }
        return roots
    }

    func cliAddProject(_ caller: UUID, form: [String: String], json: Bool) -> AgentHTTPResponse {
        guard deck.settings.sessionsMayStartSessions else { return SessionCLI.failure(403, "setting_off", exit: .refused) }
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        let raw = form["path"] ?? ""
        // Already a project: nothing to check or count.
        if case .found(let id) = SessionCLI.project(raw, callerProject: nil, projects: deck.projects), raw.hasPrefix("/"), let project = deck.project(id) {
            return SessionCLI.answer(200, cliProjectInfo(project, existing: true), text: project.id.uuidString, exit: .ok, json: json)
        }
        let create = form["create"] == "1"
        guard cli.projectAdds.allow(caller) else {
            logAgent(callerName, inbound: true, "claudedeck project add: too many", ok: false)
            return SessionCLI.failure(429, "too_many_projects", exit: .refused)
        }
        let path: String
        switch SessionCLI.projectFolder(raw, create: create, createRoots: cliCreateRoots) {
        case .failure(let refusal):
            logAgent(callerName, inbound: true, "claudedeck project add \(raw): \(refusal.rawValue)", ok: false)
            return refusal.response
        case .success(let folder): path = folder
        }
        if let existing = deck.projects.first(where: { SessionCLI.resolved($0.path) == path }) {
            return SessionCLI.answer(200, cliProjectInfo(existing, existing: true), text: existing.id.uuidString, exit: .ok, json: json)
        }
        let name = (form["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let groupName = (form["group"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var added: Project?
        mutate(userInitiated: false) { deck in
            let project = deck.addProject(path: path)
            guard let index = deck.projects.firstIndex(where: { $0.id == project.id }) else { return }
            if !name.isEmpty { deck.projects[index].name = String(name.prefix(80)) }
            if !groupName.isEmpty {
                let group = deck.groups.first { $0.name.caseInsensitiveCompare(groupName) == .orderedSame } ?? deck.addGroup(name: String(groupName.prefix(80)))
                deck.projects[index].groupID = group.id
            }
            added = deck.projects[index]
        }
        guard let project = added else { return SessionCLI.failure(409, "not_added", exit: .failed) }
        logAgent(callerName, inbound: true, "claudedeck project add · \(project.name) · \(project.path)" + (create ? " (created)" : ""))
        queueStartNotice(caller, String(localized: "Added the project \(project.name)"))
        return SessionCLI.answer(200, cliProjectInfo(project, existing: false), text: project.id.uuidString, exit: .ok, json: json)
    }

    // MARK: New Claude sessions

    func cliNewSession(_ caller: UUID, project ref: String, form: [String: String], json: Bool) async -> AgentHTTPResponse {
        guard deck.settings.sessionsMayStartSessions else { return SessionCLI.failure(403, "setting_off", exit: .refused) }
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        // `send ID --fresh`: a new session in ID's project (with ID's options), not a message to ID.
        var fresh: DeckSession?
        if let from = form["from"]?.trimmingCharacters(in: .whitespaces), !from.isEmpty {
            switch SessionCLI.target(from, caller: caller, sessions: deck.sessions.map(\.id)) {
            case .found(let id): fresh = deck.session(id)
            case .unknown: return SessionCLI.failure(404, "unknown_session", exit: .unknown)
            case .ambiguous: return SessionCLI.failure(400, "ambiguous", exit: .usage)
            }
            guard let fresh else { return SessionCLI.failure(404, "unknown_session", exit: .unknown) }
            guard fresh.kind == .claude else { return SessionCLI.failure(400, "not_claude", exit: .usage) }
        }
        let projectID: UUID
        if let fresh {
            projectID = fresh.projectID
        } else {
            switch SessionCLI.project(ref, callerProject: deck.session(caller)?.projectID, projects: deck.projects) {
            case .found(let id): projectID = id
            case .unknown: return SessionCLI.failure(404, "unknown_project", exit: .unknown)
            case .ambiguous: return SessionCLI.failure(400, "ambiguous", exit: .usage)
            }
        }
        guard let project = deck.project(projectID) else { return SessionCLI.failure(404, "unknown_project", exit: .unknown) }
        var prompt = (form["prompt"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Its title comes from the task, not from the report line put before it.
        var name = (form["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if fresh != nil {
            if name.isEmpty { name = String((prompt.split(separator: "\n").first.map(String.init) ?? "").prefix(80)) }
            prompt = SessionCLI.freshPrompt(prompt, callerName: callerName, caller: caller)
        }
        guard prompt.count <= SessionCLI.maxText else { return SessionCLI.failure(400, "too_long", exit: .usage) }
        switch TerminalAgent.parse(form["agent"] ?? "") {
        case .failure: return SessionCLI.failure(400, "unknown_agent", exit: .usage)
        case .success(let agent?):
            guard fresh == nil else { return SessionCLI.failure(400, "not_claude", exit: .usage) }
            guard deck.settings.allows(agent) else { return SessionCLI.failure(403, "\(agent.cliName)_turned_off_in_settings", exit: .refused) }
            return cliNewAgentSession(caller, agent: agent, project: project, name: name, prompt: prompt, form: form, json: json)
        case .success(nil): break
        }
        let worktree = (form["worktree"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !worktree.isEmpty {
            guard DeckData.isValidWorktreeName(worktree) else { return SessionCLI.failure(400, "bad_worktree", exit: .usage) }
            guard isGitRepository(project) else { return SessionCLI.failure(400, "not_a_repository", exit: .usage) }
        }
        // Permission mode, allowed tools, model, effort: the flags, else the project's preset.
        let given: ClaudeLaunchOptions
        switch SessionCLI.launchOptions(form) {
        case .failure(let refusal): return refusal.response
        case .success(let options): given = options.isEmpty ? fresh?.launchOptions ?? options : options
        }
        if let refusal = cliLaunchRefusal(given.over(cliPreset(for: projectID)?.options)) {
            logAgent(callerName, inbound: true, "claudedeck new · \(project.name): refused (\(refusal.rawValue))", ok: false)
            return refusal.response
        }
        var skill = (form["skill"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if skill.hasPrefix("/") { skill.removeFirst() }
        if !skill.isEmpty, let refusal = cliSkillRefusal(skill, project: project) { return refusal.response }
        let account: String?
        switch cliAccountChoice(form) {
        case .failure(let refusal): return refusal.response
        case .success(let choice): account = choice
        }
        var request = CLIQueuedStart(id: SessionCLI.newQueueID(), caller: caller, callerName: callerName, projectID: projectID,
                                     name: name, prompt: prompt,
                                     worktree: worktree, skill: skill.isEmpty ? nil : skill, options: given)
        request.account = account
        // An overloaded or busy Mac (Settings › Resources): refused (`429 overloaded` / `busy`), or
        // queued until starts are no longer held. Before the rate limit, so a refusal doesn't use
        // up one of the caller's starts. A late sample is refreshed first.
        await systemLoad.sampleIfStale()
        let heldBy = systemLoad.level == .busy ? "busy" : "overloaded"
        switch LoadThrottle.start(level: systemLoad.level, busyAction: deck.settings.load.busyAction, enabled: deck.settings.load.throttle,
                                  queue: form["queue"] == "1") {
        case .allow: break
        case .refuse:
            logAgent(callerName, inbound: true, "claudedeck new · \(project.name): refused (the Mac is \(systemLoad.level.rawValue))", ok: false)
            return SessionCLI.failure(429, heldBy, exit: .refused)
        case .queue:
            return cliEnqueue(request, reason: heldBy, json: json)
        }
        let running = cliRunningStarted
        if let refusal = SessionCLI.admitStart(caller: caller, runningStarted: running, cap: deck.settings.maxStartedSessions, book: &cli) {
            guard form["queue"] == "1", refusal.status == 429 else {
                logAgent(callerName, inbound: true, "claudedeck new · \(project.name): refused (rate limit or cap)", ok: false)
                return refusal
            }
            return cliEnqueue(request, reason: running >= deck.settings.maxStartedSessions ? "too_many_running" : "too_many_starts", json: json)
        }
        switch await cliStart(request) {
        case .failure(let refusal): return refusal.response
        case .success(let info): return SessionCLI.answer(200, info, text: info.id.uuidString, exit: .ok, json: json)
        }
    }

    /// Claude sessions `claudedeck new` started that are running (the cap counts these).
    /// Agent-started sessions that are working now: the cap counts these only. One waiting for its
    /// next prompt, a question or a permission is passive and doesn't take a place; a session that
    /// started in the last minute does (it hasn't reported working yet), so a burst of `new`s
    /// can't slip past the cap.
    var cliRunningStarted: Int {
        deck.sessions.filter { session in
            guard session.startedBy != nil, terminals.isRunning(session.id) else { return false }
            if let since = runningSince(session.id), Date().timeIntervalSince(since) < 60 { return true }
            return status(of: session.id).display.isRunning
        }.count
    }

    /// Starts what `new` asked for (now, or when the queue gets room). The options are the
    /// command's over the project's preset at this moment.
    func cliStart(_ request: CLIQueuedStart) async -> Result<SessionCLIStarted, AgentHTTPRequestRefusal> {
        let caller = request.caller, callerName = request.callerName
        guard let project = deck.project(request.projectID) else { return .failure(.init(SessionCLI.failure(404, "unknown_project", exit: .unknown))) }
        let options = request.options.over(cliPreset(for: project.id)?.options)
        if let refusal = cliLaunchRefusal(options) { return .failure(.init(refusal.response)) }
        let prompt = SessionCLI.skillPrompt(request.skill, prompt: request.prompt)
        let worktree = request.worktree, given = request.name
        // Claude Code's folder-trust question would stop the session before it starts.
        let trust = await trustFolderForStartedSession(project.path)
        // The owner's selection stays where it was, as with `claudedeck open`.
        let focused = selectedSessionID
        let launchOptions = options.isEmpty ? nil : options
        // `--account auto`: the first account with room right now (a queued start decides when it starts);
        // not given: the project's pin or the account new sessions use, decided by `launch`.
        let account = request.account.map { $0 == ClaudeAccounts.autoID ? accountForNewSession(ClaudeAccounts.autoID, project: project.id) : $0 }
            .flatMap { hasOtherAccounts || $0 != ClaudeAccounts.defaultID ? $0 : nil }
        let started: UUID?
        if worktree.isEmpty {
            let firstLine = request.prompt.split(separator: "\n").first.map(String.init)
            let title = given.isEmpty ? firstLine ?? request.skill.map { "/\($0)" } : given
            started = newSession(in: project.id, title: title.flatMap { $0.isEmpty ? nil : $0 }, startedBy: caller, launchOptions: launchOptions,
                                 account: account, accountChosen: request.account != ClaudeAccounts.autoID)
        } else {
            started = newWorktreeSession(in: project.id, worktreeName: worktree, startedBy: caller, launchOptions: launchOptions,
                                         account: account, accountChosen: request.account != ClaudeAccounts.autoID)
        }
        selectedSessionID = focused
        guard let id = started else { return .failure(.init(SessionCLI.failure(409, "not_started", exit: .failed))) }
        mutate(userInitiated: false) { deck in
            deck.updateSession(id) {
                $0.startedBy = caller
                if !worktree.isEmpty, !given.isEmpty { $0.name = String(given.prefix(80)) }
            }
        }
        typeWhenClaudeIsUp(prompt, into: id)
        let name = deck.session(id)?.name ?? project.name
        logAgent(callerName, inbound: true, "claudedeck new · \(name) in \(project.name)" + (request.prompt.isEmpty ? "" : " (with a prompt)")
                 + (request.skill.map { " · skill \($0)" } ?? "") + (options.isEmpty ? "" : " · \(options.summary)"))
        switch trust {
        case .trusted(let folder):
            logAgent(callerName, inbound: true, "claudedeck new · \(name): trusted the folder \(folder) for Claude Code")
            queueStartNotice(caller, String(localized: "Started \(name) in \(project.name) and trusted its folder"))
        case .failed(let reason):
            logAgent(callerName, inbound: true, "claudedeck new · \(name): couldn't trust the folder (\(reason)); Claude Code will ask", ok: false)
            queueStartNotice(caller, String(localized: "Started \(name) in \(project.name); Claude Code asks whether to trust its folder"))
        case .skipped(let reason):
            // A folder the rules leave alone may well be trusted already: the plain notice.
            logAgent(callerName, inbound: true, "claudedeck new · \(name): folder trust left to Claude Code (\(reason))")
            queueStartNotice(caller, String(localized: "Started \(name) in \(project.name)"))
        case .alreadyTrusted:
            queueStartNotice(caller, String(localized: "Started \(name) in \(project.name)"))
        }
        onCountsChanged?()
        return .success(SessionCLIStarted(id: id, name: name, projectId: project.id, project: project.name, worktree: worktree.isEmpty ? nil : worktree))
    }

    enum StartedSessionTrust: Equatable {
        case alreadyTrusted
        case trusted(String)
        /// The rules leave this folder alone (`ClaudeTrust.Refusal`).
        case skipped(String)
        /// It should have been trusted, but writing the config didn't work.
        case failed(String)
    }

    /// Marks the folder trusted in Claude Code's config before a session another session started
    /// launches there (ClaudeTrust.swift), when the setting is on and the folder passes the
    /// `project add` path rules. Sessions the owner starts never come here.
    func trustFolderForStartedSession(_ path: String) async -> StartedSessionTrust {
        let folder: String
        switch ClaudeTrust.decide(startedByCLI: true, settingOn: deck.settings.sessionsMayStartSessions, path: path, roots: cliCreateRoots) {
        case .failure(let refusal): return .skipped(refusal.rawValue)
        case .success(let resolved): folder = resolved
        }
        guard let file = ClaudeTrust.configFile(environment: ProcessInfo.processInfo.environment,
                                                home: FileManager.default.homeDirectoryForCurrentUser.path, demo: Self.isDemo) else {
            return .failed("no_config_file")
        }
        let outcome = await Task.detached { ClaudeTrust.trust(folder, in: file) }.value
        switch outcome {
        case .trusted: return .trusted(folder)
        case .alreadyTrusted: return .alreadyTrusted
        case .failed(let reason): return .failed(reason)
        }
    }

    /// One notification per burst: what a caller did in the next 3 seconds goes out together.
    func queueStartNotice(_ caller: UUID, _ line: String) {
        let first = cli.startNotices[caller] == nil
        cli.startNotices[caller, default: []].append(line)
        guard first else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, let lines = self.cli.startNotices.removeValue(forKey: caller), !lines.isEmpty else { return }
            self.onSessionNotice?(caller, SessionCLI.startNotice(lines))
        }
    }

    // MARK: ServerPlan

    /// `claudedeck server …`. The call runs apart from this request (`ApprovalCallJob`): when it
    /// needs the owner, this request answers "pending approval a_…" (202, exit 75) at once and the
    /// call goes on here; the script long-polls `approval wait` for its answer.
    func cliServer(_ caller: UUID, command: String, method: String, form: [String: String], json: Bool) async -> AgentHTTPResponse {
        guard deck.settings.sessionsMayUseServerPlan else { return SessionCLI.failure(403, "setting_off", exit: .refused) }
        guard ServerPlanController.shared.client != nil else { return SessionCLI.failure(403, "serverplan_off", exit: .refused) }
        let job = ApprovalCallJob()
        let replay = ApprovalReplay(caller: caller, command: command, method: method, form: form, json: json)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let (response, line) = await self.runServerCall(replay, job: job)
            job.finish(response)
            for id in job.approvalIDs { self.approvalCallFinished(id, response, line: line) }
        }
        await job.waitForAnswerOrApproval()
        if let response = job.response {
            approvalCalls.delivered.formUnion(job.approvalIDs)
            return response
        }
        return approvalPendingResponse(job.approvalIDs[0], json: json)
    }

    /// Runs one `claudedeck server` call; returns its answer and a line for the approval message.
    func runServerCall(_ call: ApprovalReplay, job: ApprovalCallJob) async -> (AgentHTTPResponse, String) {
        let caller = call.caller, command = call.command
        guard deck.settings.sessionsMayUseServerPlan else { return (SessionCLI.failure(403, "setting_off", exit: .refused), "failed: setting_off") }
        let controller = ServerPlanController.shared
        guard let client = controller.client else { return (SessionCLI.failure(403, "serverplan_off", exit: .refused), "failed: serverplan_off") }
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        var me = controller.me
        if me == nil || ServerPlanCLI.commands[command]?.v11 == true { me = (try? await client.me()) ?? me }
        let runner = ServerPlanCLI.Runner(client: client, me: me, approve: { [weak self] command, target, summary in
            await self?.serverCallApproval(call, command: command, target: target, summary: summary, job: job) ?? false
        }, log: { [weak self] line in
            Task { @MainActor in self?.logAgent(callerName, inbound: true, "claudedeck server \(line)") }
        }, decision: { [weak self] id in
            await MainActor.run { self?.decisions.decision(id) }
        })
        let outcome = await runner.run(command, method: call.method, form: call.form)
        if command == "domain-buy", (200..<300).contains(outcome.status) { domainBoughtNotice(outcome.json) }
        // Reads are many (`--wait` polls): only what changes something, or fails, is logged.
        if ServerPlanCLI.commands[command]?.method != "GET" || outcome.exit != .ok && outcome.exit != .timeout {
            logAgent(callerName, inbound: true, "claudedeck server \(command)" + (outcome.status >= 300 ? ": \(outcome.text)" : ""), ok: outcome.status < 300)
        }
        let text = Approvals.oneLine(outcome.text)
        let line = outcome.status < 300 ? (text.isEmpty ? "done" : text) : "failed: \(text)"
        return (outcome.response(json: call.json), line)
    }

    /// A gate the call hit. After a relaunch the owner's earlier yes covers the first gate that
    /// matches it exactly (a purchase also needs the same price summary); everything else asks.
    private func serverCallApproval(_ call: ApprovalReplay, command: String, target: String, summary: String?,
                                    job: ApprovalCallJob) async -> Bool {
        if let approved = job.preApproved {
            job.preApproved = nil
            let text = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if approved.command == command, approved.target == target, !approved.isPurchase || approved.summary == text {
                logAgent(approved.session, inbound: true, "approval \(approved.id) \(command) \(target): sent with the confirm after the relaunch")
                return true
            }
        }
        // A purchase spends money: its own card, whatever any setting says.
        if command == "domain-buy" { return await ownerApprovesPurchase(call.caller, domain: target, summary: summary, call: call, job: job) }
        return await ownerApproves(call.caller, command: command, target: target, summary: summary, call: call, job: job)
    }

    /// The owner's approval for a gated ServerPlan action: a card in the Approvals tab (and a
    /// notification), never a modal dialog; no answer within the approval wait time is a no.
    func ownerApproves(_ caller: UUID, command: String, target: String, summary: String?,
                       call: ApprovalReplay? = nil, job: ApprovalCallJob? = nil) async -> Bool {
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        let approval = makeApproval(caller, kind: .serverPlan, command: command, target: target, summary: summary,
                                    title: String(localized: "\(callerName) wants to run “\(command)” on \(target)"))
        return await awaitApproval(approval, replay: call, job: job)
    }

    /// The owner's approval for `server domain buy`: a card with the panel's price summary and a
    /// plain "this is a real purchase". Only the card's Buy button on the Mac says yes (not the
    /// notification, not a phone); no answer within the approval wait time is a no.
    func ownerApprovesPurchase(_ caller: UUID, domain: String, summary: String?,
                               call: ApprovalReplay? = nil, job: ApprovalCallJob? = nil) async -> Bool {
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        let approval = makeApproval(caller, kind: .domainPurchase, command: "domain-buy", target: domain, summary: summary,
                                    title: String(localized: "\(callerName) wants to buy the domain \(domain)"))
        return await awaitApproval(approval, replay: call, job: job)
    }

    /// A Mac (and phone) notification once a session bought a domain.
    private func domainBoughtNotice(_ json: Data) {
        let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
        let domain = object["domain"] as? String ?? "?"
        let charged = (object["charged_amount"] as? NSNumber).map { String(format: "%.2f", $0.doubleValue) } ?? "?"
        let currency = object["currency"] as? String ?? ""
        let years = (object["years"] as? NSNumber)?.intValue ?? 1
        ServerPlanController.shared.onNotice?(ServerPlanNotice(
            title: String(localized: "Domain bought: \(domain)"),
            body: String(localized: "\(years) year(s), charged \(charged) \(currency) to the Namecheap balance."),
            id: "serverplan-domain-\(domain)", deploymentID: nil, isFailure: false))
    }
}
