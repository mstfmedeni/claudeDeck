import ClaudeDeckCore
import Foundation

/// `claudedeck account list|current|switch` (AppModel+Accounts): the accounts and their usage,
/// the caller's account, and moving the caller itself to another one.
extension AppModel {
    func cliAccountInfos(caller: UUID) -> [SessionCLIAccountInfo] {
        let settings = deck.settings
        let active = effectiveNewSessionAccount()
        let current = deck.session(caller).map(accountID(of:))
        let away = awaySessions()
        let reserve = settings.accountReserve
        let reserved = reserve.isActive(accountStandings)
        return settings.accountPriority.enumerated().map { index, id in
            let standing = accountStanding(id)
            let usage = standing.usage
            let running = deck.sessions.filter { $0.kind == .claude && terminals.isRunning($0.id) && accountID(of: $0) == id }.count
            var info = SessionCLIAccountInfo(name: id, label: accountLabel(id), priority: index + 1, active: id == active, current: id == current,
                                         loggedIn: standing.loggedIn, fiveHour: usage?.fiveHour?.usedPercent, weekly: usage?.sevenDay?.usedPercent,
                                         limited: standing.isLimited(), nearLimit: standing.isNearLimit(threshold: settings.accountNearLimitPercent),
                                         resetAt: standing.resetsAt(), sessions: running)
            info.away = away.filter { $0.account == id }
            info.main = id == reserve.mainAccount
            info.reserved = info.main && reserved
            return info
        }
    }

    /// Claude sessions not on the account they belong on (AccountPolicy.returnTarget), and why.
    func awaySessions() -> [SessionCLIAwaySession] {
        guard hasOtherAccounts else { return [] }
        return deck.sessions.compactMap { session in
            guard session.kind == .claude, session.claudeSessionID != nil, var facts = accountMoveFacts(session.id) else { return nil }
            facts.backgroundTasks = backgroundTaskCheck[session.id]?.running ?? false
            let running = terminals.isRunning(session.id)
            let decision = returnDecision(session, facts: facts, running: running)
            let to: String
            switch decision {
            case .home: return nil
            case .move(let target): to = target
            case .stay(let target, _): to = target
            }
            return SessionCLIAwaySession(id: session.id, name: session.name, account: facts.account, belongsOn: to,
                                         running: running, decision: decision)
        }
    }

    func cliAccounts(_ caller: UUID, json: Bool) -> AgentHTTPResponse {
        let infos = cliAccountInfos(caller: caller)
        let away = ClaudeAccounts.awayText(infos.flatMap(\.away))
        // Antigravity's quota under the Claude accounts (text only; --json stays the accounts array).
        let agy = (shownAntigravityUsage.map { "\n\n" + $0.listLine() } ?? "") + (shownCodexUsage.map { "\n" + $0.listLine() } ?? "")
        let text = ClaudeAccounts.listText(infos) + "\n" + currentReserve.text + (away.isEmpty ? "" : "\n\n" + away) + agy
        return SessionCLI.answer(200, infos, text: text, exit: .ok, json: json)
    }

    func cliCurrentAccount(_ caller: UUID, json: Bool) -> AgentHTTPResponse {
        guard let info = cliAccountInfos(caller: caller).first(where: \.current) else {
            return SessionCLI.failure(404, "unknown_session", exit: .unknown)
        }
        return SessionCLI.answer(200, info, text: info.name, exit: .ok, json: json)
    }

    /// The caller moves itself: answered first, then (a moment later, once the command has
    /// printed) its `claude` ends and resumes on the other account.
    func cliSwitchAccount(_ caller: UUID, form: [String: String], json: Bool) async -> AgentHTTPResponse {
        guard let session = deck.session(caller), session.kind == .claude else { return SessionCLI.failure(400, "not_claude", exit: .usage) }
        guard hasOtherAccounts else { return SessionCLI.failure(409, "no_account", exit: .failed) }
        guard !isAccountPinned(session) else { return SessionCLI.failure(409, "pinned", exit: .refused) }
        let from = accountID(of: session)
        let wanted = (form["to"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String
        if wanted.isEmpty || wanted == ClaudeAccounts.autoID {
            for id in deck.settings.accountPriority where id != from { await usageMonitor(forAccount: id)?.refresh() }
            refreshAccountLogins()
            guard let pick = accountSwitchCandidate(for: caller) else { return SessionCLI.failure(409, "no_account", exit: .failed) }
            target = pick
        } else {
            guard wanted == ClaudeAccounts.defaultID || deck.settings.account(wanted) != nil else {
                return SessionCLI.failure(404, "unknown_account", exit: .unknown)
            }
            target = wanted
        }
        guard target != from else { return SessionCLI.failure(409, "same_account", exit: .failed) }
        refreshAccountLogins()
        let standing = accountStanding(target)
        guard standing.loggedIn else { return SessionCLI.failure(409, "not_logged_in", exit: .failed) }
        guard !standing.isLimited() else { return SessionCLI.failure(409, "account_limited", exit: .failed) }
        guard !switchingAccounts.contains(caller), !restartingSessions.contains(caller) else {
            return SessionCLI.failure(409, "switching", exit: .failed)
        }
        logAgent(session.name, inbound: true, "claudedeck account switch · \(accountLabel(from)) → \(accountLabel(target))")
        // `--to NAME`: it belongs there now; `auto`: it goes back by priority when there is room.
        let previousChoice = session.accountChoice
        let choice = wanted.isEmpty || wanted == ClaudeAccounts.autoID ? nil : target
        mutate(userInitiated: false) { $0.updateSession(caller) { $0.accountChoice = choice } }
        Task { @MainActor [weak self] in
            // The command prints and Claude's tool call returns before the process ends.
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            if case .failure(let refusal) = await self.switchAccount(caller, to: target, reason: .cli) {
                self.logAgent(session.name, inbound: true, "claudedeck account switch: not moved (\(refusal.rawValue))", ok: false)
                self.mutate(userInitiated: false) { $0.updateSession(caller) { $0.accountChoice = previousChoice } }
            }
        }
        let answer = SessionCLIAccountSwitch(from: from, to: target)
        return SessionCLI.answer(200, answer, text: "switching \(from) → \(target): this session ends and resumes there in a moment",
                                 exit: .ok, json: json)
    }

    /// `account remove NAME`: idle sessions on it move to the default account first (the same
    /// conversation resumes there); working or waiting ones refuse it. Then it goes as with
    /// Settings' minus button: its folder to the Trash, its sessions and projects to default.
    func cliRemoveAccount(_ caller: UUID, form: [String: String], json: Bool) async -> AgentHTTPResponse {
        let name = (form["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return SessionCLI.failure(400, "missing_name", exit: .usage) }
        guard name != ClaudeAccounts.defaultID else { return SessionCLI.failure(409, "default_account", exit: .refused) }
        guard let account = deck.settings.account(name) else { return SessionCLI.failure(404, "unknown_account", exit: .unknown) }
        let who = deck.session(caller)?.name ?? "claudedeck"
        logAgent(who, inbound: true, "claudedeck account remove \(account.label)")
        switch await removeAccountMovingIdleSessions(account, caller: caller) {
        case .failure(let refusal):
            return SessionCLI.failure(409, "in_use", message: refusal.names.joined(separator: ", "), exit: .refused)
        case .success(let moved):
            let answer = SessionCLIAccountRemoved(name: account.id, moved: moved)
            let text = "removed \(account.id)" + (moved.isEmpty ? "" : "; moved to default: " + moved.joined(separator: ", "))
                + "\nThe login stays in the Keychain until `claude auth logout` runs on that account."
            return SessionCLI.answer(200, answer, text: text, exit: .ok, json: json)
        }
    }

    /// Sessions that block removing an account: names of the running Claude sessions on it that
    /// are working or waiting (or are the caller itself).
    struct AccountInUse: Error { let names: [String] }

    func busySessionNames(on account: ClaudeAccount, caller: UUID?) -> [String] {
        runningClaudeSessions(on: account)
            .filter { $0.id == caller || status(of: $0.id).display.isRunning || status(of: $0.id).display.isBlocked }
            .map(\.name)
    }

    /// Moves the account's idle running sessions to the default account (same conversation),
    /// then forgets the account as Settings' minus button does. Refuses while any is busy.
    /// Shared by `claudedeck account remove` and the phone's Settings › Accounts.
    func removeAccountMovingIdleSessions(_ account: ClaudeAccount, caller: UUID?) async -> Result<[String], AccountInUse> {
        let busy = busySessionNames(on: account, caller: caller)
        guard busy.isEmpty else { return .failure(AccountInUse(names: busy)) }
        var moved: [String] = []
        for session in runningClaudeSessions(on: account) {
            if case .success = await switchAccount(session.id, to: ClaudeAccounts.defaultID, reason: .manual) { moved.append(session.name) }
        }
        let left = runningClaudeSessions(on: account)
        guard left.isEmpty else { return .failure(AccountInUse(names: left.map(\.name))) }
        forgetAccount(account)
        return .success(moved)
    }

    private func runningClaudeSessions(on account: ClaudeAccount) -> [DeckSession] {
        deck.sessions.filter { $0.kind == .claude && accountID(of: $0) == account.id && terminals.isRunning($0.id) }
    }

    var currentReserve: SessionCLIAccountReserve {
        let reserve = deck.settings.accountReserve
        return SessionCLIAccountReserve(reserve, reserved: reserve.isActive(accountStandings))
    }

    /// `account reserve`: the main account, its reserve and the reserved projects.
    func cliAccountReserve(json: Bool) -> AgentHTTPResponse {
        let reserve = currentReserve
        return SessionCLI.answer(200, reserve, text: reserve.text, exit: .ok, json: json)
    }

    /// `account reserve --main NAME --at PERCENT|off --projects A,B`: values not given are kept.
    func cliSetAccountReserve(_ caller: UUID, form: [String: String], json: Bool) -> AgentHTTPResponse {
        var reserve = deck.settings.accountReserve
        let main = (form["main"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !main.isEmpty {
            guard main == ClaudeAccounts.defaultID || deck.settings.account(main) != nil else {
                return SessionCLI.failure(404, "unknown_account", exit: .unknown)
            }
            reserve.mainAccount = main
        }
        let at = (form["at"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !at.isEmpty {
            guard let percent = SessionCLIAccountReserve.parsePercent(at) else { return SessionCLI.failure(400, "bad_percent", exit: .usage) }
            reserve.percent = percent
        }
        if form["projects_given"] == "1" { reserve.projects = AccountReserve.parseProjects(form["projects"] ?? "") }
        if reserve != deck.settings.accountReserve {
            mutate { $0.settings.accountReserve = reserve }
            let who = deck.session(caller)?.name ?? "claudedeck"
            logAgent(who, inbound: true, "claudedeck account reserve · " + currentReserve.text)
        }
        let answer = currentReserve
        return SessionCLI.answer(200, answer, text: answer.text, exit: .ok, json: json)
    }

    /// `new --account NAME|auto`: nil when not given; an error for an unknown name.
    func cliAccountChoice(_ form: [String: String]) -> Result<String?, AgentHTTPRequestRefusal> {
        let raw = (form["account"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return .success(nil) }
        if raw == ClaudeAccounts.autoID || raw == ClaudeAccounts.defaultID || deck.settings.account(raw) != nil { return .success(raw) }
        return .failure(.init(SessionCLI.failure(404, "unknown_account", exit: .unknown)))
    }
}
