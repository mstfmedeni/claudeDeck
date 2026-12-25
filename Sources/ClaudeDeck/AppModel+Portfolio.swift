import ClaudeDeckCore
import Foundation

/// The Portfolio ("Portföy", Portfolio.swift): one card per app project, what each waits on, and
/// "Waiting on you" across everything (pending decisions, open needs-action inbox posts, waits
/// on the owner). Sessions fill the cards with `claudedeck app …`; the owner edits notes and
/// closes waits on the Mac or the phone. A daily digest reminds him of what has waited longer
/// than the set number of days. Kept in Application Support/portfolio.json. Contract:
/// docs/agents.md.
extension AppModel {
    // MARK: Routes

    func cliPortfolio(_ caller: UUID, route: SessionCLI.Route, form: [String: String], json: Bool) -> AgentHTTPResponse {
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        switch route {
        case .appList:
            let cards = portfolioCards
            return SessionCLI.answer(200, cards, text: SessionCLI.appListText(cards), exit: .ok, json: json)
        case .appGet(let ref):
            switch portfolioProject(caller, ref) {
            case .failure(let refusal): return refusal.response
            case .success(let project):
                let app = portfolioCard(project)
                return SessionCLI.answer(200, app, text: SessionCLI.appText(app), exit: .ok, json: json)
            }
        case .appSet(let ref):
            let project: Project
            switch portfolioWritable(caller, ref, verb: "app set") {
            case .failure(let refusal): return refusal.response
            case .success(let found): project = found
            }
            let update: PortfolioUpdate
            switch SessionCLI.portfolioUpdate(form) {
            case .failure(let refusal):
                logAgent(callerName, inbound: true, "claudedeck app set · \(project.name): refused (\(refusal.code))", ok: false)
                return SessionCLI.portfolioRefusal(refusal)
            case .success(let value): update = value
            }
            portfolio.apply(update, to: project.id, name: project.name, by: callerName)
            portfolioChanged()
            logAgent(callerName, inbound: true, "claudedeck app set · \(project.name)")
            let app = portfolioCard(project)
            return SessionCLI.answer(200, app, text: SessionCLI.appText(app), exit: .ok, json: json)
        case .appNote(let ref):
            let project: Project
            switch portfolioWritable(caller, ref, verb: "app note") {
            case .failure(let refusal): return refusal.response
            case .success(let found): project = found
            }
            let text = form["text"] ?? ""
            guard text.count <= Portfolio.maxNotes else { return SessionCLI.portfolioRefusal(InboxRefusal("too_long")) }
            portfolio.setNotes(project.id, name: project.name, text: text, append: form["append"] == "1", by: callerName)
            portfolioChanged()
            logAgent(callerName, inbound: true, "claudedeck app note · \(project.name)\(form["append"] == "1" ? " (append)" : "")")
            let app = portfolioCard(project)
            return SessionCLI.answer(200, app, text: "notes saved · \(project.name)", exit: .ok, json: json)
        case .appWaitAdd(let ref):
            let project: Project
            switch portfolioWritable(caller, ref, verb: "app wait add") {
            case .failure(let refusal): return refusal.response
            case .success(let found): project = found
            }
            var wait: PortfolioWait
            switch SessionCLI.portfolioWait(form, by: callerName) {
            case .failure(let refusal):
                logAgent(callerName, inbound: true, "claudedeck app wait add · \(project.name): refused (\(refusal.code))", ok: false)
                return SessionCLI.portfolioRefusal(refusal)
            case .success(let value): wait = value
            }
            wait.createdBySession = caller
            while portfolio.wait(wait.id) != nil { wait.id = Portfolio.newWaitID() }
            portfolio.addWait(wait, to: project.id, name: project.name)
            // A ref answered already closes it at once.
            portfolio.reconcile(decisions: decisions.decisions, messages: inbox.messages)
            portfolioChanged()
            logAgent(callerName, inbound: true, "claudedeck app wait add \(wait.id) · \(project.name) · on \(wait.on.rawValue) · "
                + String(wait.text.prefix(80)))
            let saved = portfolio.wait(wait.id)?.wait ?? wait
            return SessionCLI.answer(200, SessionCLIWait(projectId: project.id, project: project.name, wait: saved), text: saved.id,
                                     exit: .ok, json: json)
        case .appWaitDone(let id):
            guard Portfolio.isValidWaitID(id), let found = portfolio.wait(id) else {
                return SessionCLI.failure(404, "unknown_wait", exit: .unknown)
            }
            if case .failure(let refusal) = portfolioWritable(caller, found.projectID.uuidString, verb: "app wait done") { return refusal.response }
            guard let wait = portfolio.setWaitDone(id, true, by: callerName) else { return SessionCLI.failure(404, "unknown_wait", exit: .unknown) }
            portfolioChanged()
            logAgent(callerName, inbound: true, "claudedeck app wait done \(wait.id)")
            let name = deck.project(found.projectID)?.name ?? portfolio.app(found.projectID)?.project ?? ""
            return SessionCLI.answer(200, SessionCLIWait(projectId: found.projectID, project: name, wait: wait), text: "done \(wait.id)",
                                     exit: .ok, json: json)
        case .appWaitList:
            var projectID: UUID?
            let ref = (form["project"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !ref.isEmpty {
                switch portfolioProject(caller, ref) {
                case .failure(let refusal): return refusal.response
                case .success(let project): projectID = project.id
                }
            }
            var party: WaitParty?
            if let on = form["on"], !on.isEmpty {
                guard let known = WaitParty(rawValue: on) else { return SessionCLI.portfolioRefusal(InboxRefusal("bad_party")) }
                party = known
            }
            let known = Set(deck.projects.map(\.id))
            let list = portfolio.openWaits(project: projectID, on: party).filter { known.contains($0.app.projectID) }.map {
                SessionCLIWait(projectId: $0.app.projectID, project: deck.project($0.app.projectID)?.name ?? $0.app.project, wait: $0.wait)
            }
            return SessionCLI.answer(200, list, text: SessionCLI.waitListText(list), exit: .ok, json: json)
        default:
            return SessionCLI.failure(404, "not_found", exit: .unknown)
        }
    }

    /// The project `ref` names; an unknown one answers with the close matches.
    private func portfolioProject(_ caller: UUID, _ ref: String) -> Result<Project, AgentHTTPRequestRefusal> {
        switch SessionCLI.project(ref, callerProject: deck.session(caller)?.projectID, projects: deck.projects) {
        case .found(let id):
            if let project = deck.project(id) { return .success(project) }
            return .failure(.init(SessionCLI.unknownAppProject(ref, names: deck.projects.map(\.name))))
        case .unknown: return .failure(.init(SessionCLI.unknownAppProject(ref, names: deck.projects.map(\.name))))
        case .ambiguous: return .failure(.init(SessionCLI.failure(400, "ambiguous", exit: .usage)))
        }
    }

    /// A project the caller may write: its own, or any from a coordinator project (the rule of
    /// `project status set`).
    private func portfolioWritable(_ caller: UUID, _ ref: String, verb: String) -> Result<Project, AgentHTTPRequestRefusal> {
        let project: Project
        switch portfolioProject(caller, ref) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): project = found
        }
        let session = deck.session(caller)
        let coordinator = session.flatMap { deck.project($0.projectID) }?.isCoordinator ?? false
        guard ProjectStatus.mayWrite(callerProject: session?.projectID, target: project.id, callerIsCoordinator: coordinator) else {
            logAgent(session?.name ?? "claudedeck", inbound: true, "claudedeck \(verb) · \(project.name): refused (not its project)", ok: false)
            return .failure(.init(SessionCLI.notYourApp))
        }
        return .success(project)
    }

    // MARK: What the views show

    /// Every app card in the sidebar's order (blank ones for "Apps" projects without data).
    var portfolioCards: [PortfolioApp] {
        Portfolio.appCards(projects: deck.projects, groups: deck.groups, book: portfolio)
    }

    /// The project of the app card that holds wait `id`.
    func portfolioCardID(forWait id: String) -> UUID? {
        portfolioCards.first { $0.waits.contains { $0.id.caseInsensitiveCompare(id) == .orderedSame } }?.projectID
    }

    func portfolioCard(_ project: Project) -> PortfolioApp {
        var app = portfolio.app(project.id) ?? PortfolioApp(projectID: project.id, project: project.name)
        app.project = project.name
        return app
    }

    /// Everything waiting on the owner, oldest first (every project, not only apps).
    var ownerWaitItems: [OwnerWaitItem] {
        OwnerWaiting.items(apps: portfolioCards, decisions: decisions.decisions, messages: inbox.messages)
    }

    /// Plain waits on the owner (not tied to an open decision or needs-action message): the
    /// Portfolio row's badge.
    var portfolioWaitItems: [OwnerWaitItem] { OwnerWaiting.plainWaits(ownerWaitItems) }

    /// Plain waits past the reminder threshold (the Portfolio badge turns orange).
    var portfolioWaitOverdueCount: Int {
        OwnerWaiting.overdue(portfolioWaitItems, days: portfolio.reminders.days, now: portfolioClock).count
    }

    /// Items past the reminder threshold (the digest and the Portfolio header). Reads
    /// `portfolioClock`, so it follows the minute tick.
    var portfolioOverdueCount: Int {
        OwnerWaiting.overdue(ownerWaitItems, days: portfolio.reminders.days, now: portfolioClock).count
    }

    // MARK: The owner's edits (Mac and phone)

    func setPortfolioNotes(_ projectID: UUID, text: String, by who: String = "owner") {
        guard let project = deck.project(projectID) else { return }
        let text = String(text.prefix(Portfolio.maxNotes))
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) != portfolio.app(projectID)?.notes else { return }
        portfolio.setNotes(projectID, name: project.name, text: text, append: false, by: who)
        portfolioChanged()
        logAgent("ClaudeDeck", inbound: false, "portfolio notes of \(project.name) edited by the \(who)")
    }

    @discardableResult
    func setPortfolioWaitDone(_ id: String, _ done: Bool, by who: String = "owner") -> Bool {
        let before = portfolio.wait(id)?.wait
        guard portfolio.setWaitDone(id, done, by: who) != nil else { return false }
        portfolioChanged()
        logAgent("ClaudeDeck", inbound: false, "portfolio wait \(id) \(done ? "done" : "open again") by the \(who)")
        // The owner closed it: the session that added it hears it (the session itself, if still
        // there; older waits only know its name).
        if done, let wait = before, !wait.done, who == "owner" || who == "phone", let session = waitCreator(wait) {
            let delivery = deliverOwnerText(session.id, text: OwnerInbox.waitDoneText(id: wait.id, text: wait.text),
                                            what: "portfolio wait \(wait.id) done")
            logAgent(session.name, inbound: false, "portfolio wait \(wait.id) done told the session · " + Self.decisionDeliveryLog(delivery))
        }
        return true
    }

    func setPortfolioReminders(_ change: (inout PortfolioReminderSettings) -> Void) {
        var settings = portfolio.reminders
        change(&settings)
        guard settings != portfolio.reminders else { return }
        let moved = settings.hour != portfolio.reminders.hour || settings.minute != portfolio.reminders.minute
        portfolio.reminders = settings
        // A moved time counts from now: today's new moment, if already past, isn't fired at once.
        if moved, PortfolioDigest.isDue(now: Date(), last: portfolio.lastDigestAt, settings: settings) {
            portfolio.lastDigestAt = Date()
        }
        portfolioChanged()
    }

    // MARK: Waits that close themselves

    /// Open waits on `ref` (a message or decision), taken just before the owner settles it.
    func openWaits(on ref: String) -> [PortfolioWait] {
        portfolio.openWaits().map(\.wait).filter { $0.ref?.caseInsensitiveCompare(ref) == .orderedSame }
    }

    /// The owner settled `ref` and these waits on it closed with it: each session that added
    /// one hears it, except `told` (the session that posted the message or asked the decision,
    /// which already got its own notice). One notice per wait; waits of other sessions only.
    func tellWaitCreators(_ waits: [PortfolioWait], settled ref: String, told: UUID?) {
        for wait in waits where portfolio.wait(wait.id)?.wait.done == true {
            guard let target = waitCreator(wait), target.id != told else { continue }
            let delivery = deliverOwnerText(target.id, text: OwnerInbox.waitSettledText(id: wait.id, text: wait.text, ref: ref),
                                            what: "portfolio wait \(wait.id) closed by \(ref)")
            logAgent(target.name, inbound: false, "portfolio wait \(wait.id) closed by \(ref) told the session · " + Self.decisionDeliveryLog(delivery))
        }
    }

    /// The Claude session that added a wait: still in the deck, removed but resumable (it comes
    /// back with the notice), or for older waits the session with its name.
    /// The session the Portfolio writes to for a project: the one named after it (its lead),
    /// else the running one active last, else any active last. Nil: no Claude session.
    func portfolioTarget(_ projectID: UUID) -> DeckSession? {
        let claude = deck.sessions.filter { $0.projectID == projectID && $0.kind == .claude }
        let name = deck.project(projectID)?.name
        let latest: (DeckSession, DeckSession) -> Bool = { ($0.lastActivityAt ?? $0.createdAt) < ($1.lastActivityAt ?? $1.createdAt) }
        return claude.first { $0.name == name }
            ?? claude.filter { terminals.isRunning($0.id) }.max(by: latest)
            ?? claude.max(by: latest)
    }

    /// The owner writes to a project from its Portfolio card: an Owner Inbox message to its
    /// session (portfolioTarget), typed in at once or resuming it. Nil when it went.
    func writeFromPortfolio(project projectID: UUID, text: String) -> String? {
        guard let target = portfolioTarget(projectID) else { return String(localized: "This project has no Claude session to write to.") }
        return composeInbox(to: target.id, text: text, from: "from the Portfolio") == nil
            ? String(localized: "The message couldn't be sent.") : nil
    }

    /// The owner answers a wait: a message to the session that added it (else the project's),
    /// naming the wait. Nil when it went.
    func replyToWait(_ id: String, text raw: String) -> String? {
        guard let (projectID, wait) = portfolio.wait(id) else { return String(localized: "This wait is gone.") }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let creator = waitCreator(wait).flatMap { deck.session($0.id) }
        guard let target = creator ?? portfolioTarget(projectID) else {
            return String(localized: "This project has no Claude session to write to.")
        }
        let body = "Re \(wait.id) (\"\(wait.text.replacingOccurrences(of: "\n", with: " "))\"):\n\(text)"
        return composeInbox(to: target.id, text: body, from: "about \(wait.id) in the Portfolio") == nil
            ? String(localized: "The message couldn't be sent.") : nil
    }

    func waitCreator(_ wait: PortfolioWait) -> (id: UUID, name: String)? {
        if let id = wait.createdBySession {
            if let session = deck.session(id) { return session.kind == .claude ? (id, session.name) : nil }
            if let tombstone = deck.tombstone(id) { return (id, tombstone.name) }
        }
        guard let name = wait.createdBy, let session = deck.sessions.first(where: { $0.name == name }),
              session.kind == .claude else { return nil }
        return (session.id, session.name)
    }

    /// Open waits whose decision was answered (or cancelled), or whose inbox message is done,
    /// are closed. Called before the decisions' and the inbox's change callbacks fire, so the
    /// snapshot they publish already shows it.
    func reconcilePortfolio() {
        let closed = portfolio.reconcile(decisions: decisions.decisions, messages: inbox.messages)
        guard !closed.isEmpty else { return }
        savePortfolio()
        logAgent("ClaudeDeck", inbound: false, "portfolio: \(closed.joined(separator: ", ")) closed (ref resolved)")
    }

    // MARK: Kept on disk (Application Support/portfolio.json)

    private var portfolioURL: URL {
        DeckDataStore.default().url.deletingLastPathComponent().appending(path: "portfolio.json")
    }

    func loadPortfolio() {
        if let data = StoreSafety.read(portfolioURL) {
            do {
                portfolio = try JSONDecoder().decode(PortfolioBook.self, from: data)
                if StoreSafety.count(of: "apps", in: data) > portfolio.apps.count {
                    StoreSafety.keepCopy(of: portfolioURL, reason: "unreadable")
                }
                portfolio.prune()
            } catch {
                StoreSafety.keepCopy(of: portfolioURL, reason: "unreadable")
                logAgent("ClaudeDeck", inbound: false, "couldn't read portfolio.json (a copy was kept): \(error.localizedDescription)", ok: false)
            }
        }
        portfolioLoaded = true
        reconcilePortfolio()
        startPortfolioReminders()
    }

    /// Saved at once (small and rare), then the phones' snapshot.
    func portfolioChanged() {
        savePortfolio()
        onPortfolioChanged?()
        onCountsChanged?() // the dock badge
    }

    private func savePortfolio() {
        guard portfolioLoaded else { return }
        do {
            try JSONEncoder().encode(portfolio).write(to: portfolioURL, options: .atomic)
        } catch {
            logAgent("ClaudeDeck", inbound: false, "couldn't save the portfolio: \(error.localizedDescription)", ok: false)
        }
    }

    // MARK: The daily digest

    /// Every minute: the clock the overdue badge reads, and the digest when it is due (a Mac
    /// that slept through the moment catches up once on waking).
    private func startPortfolioReminders() {
        portfolioTask?.cancel()
        portfolioTask = Task { @MainActor [weak self] in
            // Launch first: the notification and push handlers are set up by then.
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                guard let self else { return }
                let now = Date()
                let overdueBefore = self.portfolioOverdueCount
                self.portfolioClock = now
                if PortfolioDigest.isDue(now: now, last: self.portfolio.lastDigestAt, settings: self.portfolio.reminders) {
                    self.firePortfolioDigest(now: now)
                } else if self.portfolioOverdueCount != overdueBefore {
                    // An item crossed the threshold: the phones' badge.
                    self.onPortfolioChanged?()
                }
                self.askStaleOwnerItems(now: now)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Items open `OwnerWaiting.staleDays` days or longer: the session that opened them is
    /// asked whether they still hold, one message per session listing all its due items, at
    /// most 3 sessions a minute; each item again a week later. A stopped session resumes with
    /// it; items whose session was removed, isn't Claude or is unknown are only marked.
    func askStaleOwnerItems(now: Date = Date()) {
        let items = ownerWaitItems
        var asked = OwnerWaiting.prunedStaleAsked(portfolio.staleAsked, items: items)
        let due = OwnerWaiting.staleDue(items, asked: asked, limit: .max, now: now)
        guard !due.isEmpty || asked != portfolio.staleAsked else { return }
        var bySession: [UUID: [OwnerWaitItem]] = [:]
        var order: [UUID] = []
        for item in due {
            guard let sessionID = staleSession(item), deck.session(sessionID)?.kind == .claude else {
                asked[item.id.lowercased()] = now
                continue
            }
            if bySession[sessionID] == nil { order.append(sessionID) }
            bySession[sessionID, default: []].append(item)
        }
        for sessionID in order.prefix(3) {
            let group = bySession[sessionID] ?? []
            for item in group { asked[item.id.lowercased()] = now }
            let delivery = deliverOwnerText(sessionID, text: OwnerWaiting.staleText(group, now: now),
                                            what: "stale check " + group.map(\.id).joined(separator: ","))
            logAgent(deck.session(sessionID)?.name ?? "ClaudeDeck", inbound: false,
                     "stale check \(group.map(\.id).joined(separator: ", ")) · " + Self.decisionDeliveryLog(delivery))
        }
        portfolio.staleAsked = asked
        savePortfolio()
    }

    /// The session that opened it: the decision's or message's, else the wait's creator.
    private func staleSession(_ item: OwnerWaitItem) -> UUID? {
        switch item.kind {
        case .decision: if let id = decisions.decision(item.id)?.sessionID { return id }
        case .message: if let id = inbox.message(item.id)?.sessionID { return id }
        case .wait: return portfolio.wait(item.id)?.wait.createdBySession
        }
        return item.waitID.flatMap { portfolio.wait($0)?.wait.createdBySession }
    }

    /// The digest: counts per project of what has waited `days` days or longer, as a Mac
    /// notification and a push to the paired phones. Nothing overdue: nothing is sent (the day
    /// still counts as done).
    func firePortfolioDigest(now: Date = Date()) {
        portfolio.lastDigestAt = now
        savePortfolio()
        let overdue = OwnerWaiting.overdue(ownerWaitItems, days: portfolio.reminders.days, now: now)
        guard !overdue.isEmpty else { return }
        let digest = Self.portfolioDigestText(overdue, now: now)
        logAgent("ClaudeDeck", inbound: false, "portfolio digest: \(overdue.count) item(s) waiting on the owner")
        onPortfolioDigest?(digest.title, digest.body)
        remote.pushPortfolioDigest(title: digest.title, body: digest.body)
    }

    static func portfolioDigestText(_ overdue: [OwnerWaitItem], now: Date = Date()) -> (title: String, body: String) {
        let title = String(localized: "\(overdue.count) items waiting for you")
        let parts = OwnerWaiting.countsByProject(overdue).map { "\($0.project.isEmpty ? String(localized: "Other") : $0.project) \($0.count)" }
        var body = parts.joined(separator: " · ")
        if let oldest = overdue.first {
            body += "\n" + String(localized: "Oldest: \(oldest.title) (\(Portfolio.ageDays(since: oldest.since, now: now)) days)")
        }
        return (title, body)
    }

    // MARK: The phone (RemoteController)

    func remotePortfolio() -> RemotePortfolio {
        RemotePortfolio.make(cards: portfolioCards, owner: ownerWaitItems, settings: portfolio.reminders, now: portfolioClock)
    }

    // MARK: Showing it

    /// The Portfolio tab ("Portföy"), with "Waiting on you" when `waitingOnYou`. Inbox-only mode
    /// gives way to the sessions so the tab isn't hidden.
    func showPortfolio(waitingOnYou: Bool = false) {
        if inboxUI.mainMode == .inbox { inboxUI.mainMode = .sessions }
        tabs.open(.portfolio)
        if waitingOnYou {
            portfolioUI.filter = .owner
            portfolioUI.selected = nil
        }
        showMainWindow()
    }
}
