import ClaudeDeckCore
import Foundation

/// The Owner Inbox (OwnerInbox.swift): what sessions leave for the owner (`claudedeck inbox
/// post`, `notify`, `ask`), the owner's replies and new messages (delivered into the session as a
/// user turn, the way decision answers go), and the answers sessions give to those, read from the
/// transcript when the turn ends. Kept in Application Support/inbox.json.
extension AppModel {
    // MARK: Routes

    /// `POST /v1/cli/inbox`: returns at once with the id.
    func cliInboxPost(_ caller: UUID, form: [String: String], json: Bool) -> AgentHTTPResponse {
        guard let session = deck.session(caller) else { return SessionCLI.failure(404, "unknown_session", exit: .unknown) }
        let posted: OwnerInbox.Posted
        switch OwnerInbox.validate(title: form["title"] ?? "", body: form["body"] ?? "", ref: form["ref"] ?? "") {
        case .failure(let refusal): return SessionCLI.failure(400, refusal.code, exit: .usage)
        case .success(let value): posted = value
        }
        let projectID: UUID
        switch SessionCLI.project(form["project"] ?? "", callerProject: session.projectID, projects: deck.projects) {
        case .found(let id): projectID = id
        case .unknown: return SessionCLI.failure(404, "unknown_project", exit: .unknown)
        case .ambiguous: return SessionCLI.failure(400, "ambiguous", exit: .usage)
        }
        guard cli.inboxPosts.allow(caller) else {
            logAgent(session.name, inbound: true, "claudedeck inbox post: too many", ok: false)
            return SessionCLI.failure(429, "too_many", exit: .refused)
        }
        let message = newInboxMessage(kind: .post, session: session, projectID: projectID, title: posted.title, body: posted.body,
                                      needsAction: form["needs_action"] == "1", ref: posted.ref)
        logAgent(session.name, inbound: true, "claudedeck inbox post \(message.id)\(message.needsAction ? " (needs action)" : "") · "
            + String(posted.title.prefix(80)))
        return SessionCLI.answer(200, message, text: message.id, exit: .ok, json: json)
    }

    /// `GET /v1/cli/inbox`.
    func cliInboxList(form: [String: String], json: Bool) -> AgentHTTPResponse {
        let filter = SessionCLI.inboxListFilter(form)
        var project = filter.project
        // An id or a path names the project too: its name is what messages keep.
        if let ref = project, case .found(let id) = SessionCLI.project(ref, callerProject: nil, projects: deck.projects) {
            project = deck.project(id)?.name ?? ref
        }
        let list = inbox.list(project: project, unread: filter.unread, needsAction: filter.needsAction, all: filter.all)
        return SessionCLI.answer(200, list, text: OwnerInbox.listText(list), exit: .ok, json: json)
    }

    /// `GET /v1/cli/inbox/{id}`.
    func cliInboxGet(_ id: String, json: Bool) -> AgentHTTPResponse {
        guard OwnerInbox.isValidID(id), let message = inbox.message(id) else { return SessionCLI.failure(404, "unknown_message", exit: .unknown) }
        // The thread includes its follow-ups (posts with --ref to it).
        let followUps = InboxQuery.followUps(of: message.id, in: inbox.messages)
        return SessionCLI.answer(200, InboxThread(message: message, followUps: followUps),
                                 text: OwnerInbox.text(message, followUps: followUps), exit: .ok, json: json)
    }

    /// `POST /v1/cli/inbox/{id}/done`: any session that may post (the matter is closed).
    func cliInboxDone(_ caller: UUID, id: String, json: Bool) -> AgentHTTPResponse {
        guard OwnerInbox.isValidID(id), inbox.message(id) != nil else { return SessionCLI.failure(404, "unknown_message", exit: .unknown) }
        let name = deck.session(caller)?.name ?? "claudedeck"
        guard let message = setInboxDone(id, true, by: name) else { return SessionCLI.failure(404, "unknown_message", exit: .unknown) }
        return SessionCLI.answer(200, message, text: "done \(message.id)", exit: .ok, json: json)
    }

    struct InboxMirrorState: Encodable { var session: UUID; var mirror: Bool }

    /// `GET`/`POST /v1/cli/inbox/mirror`: the caller's own switch.
    func cliInboxMirror(_ caller: UUID, form: [String: String], json: Bool) -> AgentHTTPResponse {
        if let on = form["on"] {
            guard on == "1" || on == "0" else { return SessionCLI.failure(400, "bad_request", exit: .usage) }
            setInboxMirror(caller, on == "1", by: deck.session(caller)?.name ?? "claudedeck")
        }
        let mirror = inbox.mirrored.contains(caller)
        return SessionCLI.answer(200, InboxMirrorState(session: caller, mirror: mirror), text: "mirror \(mirror ? "on" : "off")", exit: .ok, json: json)
    }

    // MARK: Messages from sessions

    /// Adds a message from `session` (saved; the timeline, the badge and the notification follow).
    @discardableResult
    func newInboxMessage(kind: InboxMessage.Kind, session: DeckSession, projectID: UUID? = nil, title: String, body: String,
                         needsAction: Bool, ref: String? = nil, noteID: UUID? = nil) -> InboxMessage {
        var id = OwnerInbox.newID()
        while inbox.message(id) != nil { id = OwnerInbox.newID() }
        let project = projectID ?? session.projectID
        var message = InboxMessage(id: id, kind: kind, sessionID: session.id, session: session.name, projectID: project,
                                   project: deck.project(project)?.name ?? "", title: title, body: body, needsAction: needsAction, ref: ref)
        message.noteID = noteID
        inbox.add(message)
        inboxChanged(added: message)
        return message
    }

    /// A decision or approval was settled (`why`: "answered", "approved", …): the needs-action
    /// posts about it (OwnerInbox.settledBy) are marked done, so the inbox doesn't keep asking
    /// for what the owner already did. The session isn't told: it gets the answer itself.
    func closeInboxPosts(settledBy item: String, session: UUID?, createdAt: Date, why: String) {
        let ids = InboxMessage.settledBy(item, session: session, createdAt: createdAt, in: inbox.messages)
        guard !ids.isEmpty else { return }
        for id in ids { inbox.setDone(id, true) }
        inboxChanged(added: nil)
        logAgent("ClaudeDeck", inbound: false, "inbox \(ids.joined(separator: ", ")) done: \(item) \(why)")
    }

    /// `claudedeck notify`: kept in the inbox too, whatever the notification setting.
    func inboxNotice(_ caller: UUID, text: String) {
        guard let session = deck.session(caller) else { return }
        let title = OwnerInbox.title(from: text)
        newInboxMessage(kind: .notify, session: session, title: title, body: text == title ? "" : text, needsAction: false)
    }

    /// `claudedeck ask` (no agent): a needs-action message tied to the note beside the session.
    func inboxQuestion(_ caller: UUID, text: String, note: UUID) {
        guard let session = deck.session(caller) else { return }
        let title = OwnerInbox.title(from: text)
        newInboxMessage(kind: .ask, session: session, title: title, body: text == title ? "" : text, needsAction: true, noteID: note)
    }

    // MARK: The owner's side

    /// Why a reply to `message` can't go (nil: it can): the session was removed, or isn't Claude.
    func inboxReplyBlocker(_ message: InboxMessage) -> String? {
        guard let id = message.sessionID else {
            return String(localized: "The session that posted this was removed; a reply can't reach it.")
        }
        guard let session = deck.session(id) else {
            // Removed but remembered: the reply resumes it with its conversation.
            return deck.tombstone(id) != nil ? nil
                : String(localized: "The session that posted this was removed; a reply can't reach it.")
        }
        guard session.kind == .claude else { return String(localized: "This came from a plain terminal; a reply can't be typed there.") }
        return nil
    }

    /// The owner replies to a message: kept in its thread and delivered to the session as
    /// `[Owner reply to m_… "Title"]` (typed in at once, also mid-turn; resuming it when stopped).
    @discardableResult
    func replyToInbox(_ id: String, text raw: String, from place: String = "on the Mac") -> Bool {
        guard let text = OwnerInbox.cleanReply(raw), let message = inbox.message(id), inboxReplyBlocker(message) == nil,
              let sessionID = message.sessionID else { return false }
        let reply = InboxReply(from: .owner, text: text)
        // Answering a needs-action message settles it: it is marked done with the reply (the
        // session reads that in the reply), and other sessions' waits on it hear it.
        let settles = message.isOpen
        let waits = settles ? openWaits(on: message.id) : []
        inbox.addReply(message.id, reply)
        inbox.setRead(message.id, true)
        if settles { inbox.setDone(message.id, true) }
        // "queued" first: an idle session takes it at once, and that marks it delivered.
        inbox.setDelivery(message.id, reply: reply.id, "queued")
        var replyText = OwnerInbox.replyText(id: message.id, title: message.title, text: text)
        if settles { replyText += "\n\n" + OwnerInbox.replySettlesNote(id: message.id) }
        let delivery = deliverOwnerText(sessionID, text: replyText, what: "inbox \(message.id)", written: true)
        if delivery != "queued" { inbox.setDelivery(message.id, reply: reply.id, delivery) }
        if ["resumed", "resume_queued"].contains(delivery) { inboxAwaiting[sessionID] = message.id }
        // `claudedeck ask`: the answer is this reply; the note beside the session goes.
        if message.kind == .ask, let note = message.noteID { agentNoteAction(note, in: sessionID, action: .dismiss) }
        inboxChanged(added: nil)
        tellWaitCreators(waits, settled: message.id, told: sessionID)
        logAgent(message.session.isEmpty ? message.project : message.session, inbound: false,
                 "inbox \(message.id) replied \(place)\(settles ? " (marked done)" : "") · " + Self.decisionDeliveryLog(delivery))
        return true
    }

    /// The owner writes to a session (New message): a message whose source is that session,
    /// delivered as `[Owner message m_…]`. Nil when the session can't take it.
    @discardableResult
    func composeInbox(to sessionID: UUID, text raw: String, from place: String = "on the Mac") -> String? {
        guard let text = OwnerInbox.cleanReply(raw), let session = deck.session(sessionID), session.kind == .claude else { return nil }
        var id = OwnerInbox.newID()
        while inbox.message(id) != nil { id = OwnerInbox.newID() }
        let message = InboxMessage(id: id, kind: .owner, sessionID: sessionID, session: session.name, projectID: session.projectID,
                                   project: deck.project(session.projectID)?.name ?? "", title: OwnerInbox.title(from: text), body: text,
                                   needsAction: false)
        inbox.add(message)
        inbox.setDelivery(id, reply: nil, "queued")
        let delivery = deliverOwnerText(sessionID, text: OwnerInbox.ownerMessageText(id: id, text: text), what: "inbox \(id)", written: true)
        if delivery != "queued" { inbox.setDelivery(id, reply: nil, delivery) }
        if ["resumed", "resume_queued"].contains(delivery) { inboxAwaiting[sessionID] = id }
        inboxChanged(added: nil)
        logAgent(session.name, inbound: false, "inbox \(id) written \(place) · " + Self.decisionDeliveryLog(delivery))
        return id
    }

    /// "Run in <session>" on a command block (InboxMarkdown.runLines), after the owner confirmed
    /// the exact text: each line goes into the session's prompt queue as the owner, the composer's
    /// path but without the `[Owner message …]` line (a `! ` line must come first to run as
    /// Claude Code's shell escape). Never automatic. False when the session can't take it.
    @discardableResult
    func runInboxCommands(_ lines: [String], in sessionID: UUID, message id: String, from place: String = "on the Mac") -> Bool {
        let lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty, let session = deck.session(sessionID), session.kind == .claude else { return false }
        for line in lines {
            rememberOwnerPrompt(line, in: sessionID)
            enqueue(sessionID, text: line)
        }
        logAgent(session.name, inbound: false, "inbox \(id): \(lines.count) command line(s) run \(place)")
        return true
    }

    /// The text into a session as a user turn, the way a decision's answer goes: a stopped (or
    /// removed) session resumes with it, a running Claude session gets it at once (deliverOwnerNow).
    /// `written`: the owner's own words (a reply, a message), which resume it whoever stopped it.
    func deliverOwnerText(_ sessionID: UUID, text: String, what: String, written: Bool = false) -> String {
        rememberOwnerPrompt(text, in: sessionID)
        if let resumed = deliverDecisionByResume(sessionID, text: text, decision: what, byOwner: written) { return resumed }
        guard let session = deck.session(sessionID) else { return "no_session" }
        guard session.kind == .claude else { return "terminal" }
        return deliverOwnerNow(sessionID, text: text)
    }

    /// Inbox texts aren't the agents' (the mirror's owner-turn check).
    private func rememberOwnerPrompt(_ text: String, in id: UUID) {
        let key = Self.promptKey(text)
        agentTypedPrompts[id]?.removeAll { key.hasPrefix($0) || $0.hasPrefix(key) }
    }

    /// Marks it done (or open again). Logged.
    @discardableResult
    func setInboxDone(_ id: String, _ done: Bool, by who: String = "ClaudeDeck") -> InboxMessage? {
        let wasDone = inbox.message(id)?.done ?? false
        let byOwner = who == "ClaudeDeck" || who == "phone"
        let waits = done && !wasDone && byOwner ? openWaits(on: id) : []
        guard let message = inbox.setDone(id, done) else { return nil }
        inboxChanged(added: nil)
        logAgent(who, inbound: who != "ClaudeDeck", "inbox \(message.id) \(done ? "done" : "open again")")
        // The owner (Mac or phone, not a session's own `inbox done`) closed something a session
        // asked him to do: that session hears it, as it would a reply.
        var told: UUID?
        if done, !wasDone, byOwner, message.needsAction,
           [.post, .ask].contains(message.kind), let sessionID = message.sessionID,
           deck.session(sessionID).map({ $0.kind == .claude }) ?? (deck.tombstone(sessionID) != nil) {
            let delivery = deliverOwnerText(sessionID, text: OwnerInbox.doneText(id: message.id, title: message.title),
                                            what: "inbox \(message.id) done")
            told = sessionID
            logAgent(message.session.isEmpty ? message.project : message.session, inbound: false,
                     "inbox \(message.id) done told the session · " + Self.decisionDeliveryLog(delivery))
        }
        // Other sessions' waits on it closed with it: they hear it too.
        tellWaitCreators(waits, settled: message.id, told: told)
        return message
    }

    /// The timeline was at its end while visible: everything up to now is read.
    func inboxSeen(until date: Date = Date()) {
        guard inboxLoaded, date > inbox.seenUntil else { return }
        inbox.markSeen(until: date)
        saveInbox()
        onInboxChanged?(nil)
    }

    func setInboxMirror(_ sessionID: UUID, _ on: Bool, by who: String = "ClaudeDeck") {
        guard inbox.mirrored.contains(sessionID) != on else { return }
        if on { inbox.mirrored.insert(sessionID) } else { inbox.mirrored.remove(sessionID) }
        inboxChanged(added: nil)
        logAgent(who, inbound: who != "ClaudeDeck", "inbox mirror \(on ? "on" : "off") · \(deck.session(sessionID)?.name ?? "")")
    }

    /// A queued reply or message was typed into its session: delivered, and its answer awaited.
    func inboxTextTyped(_ text: String, into sessionID: UUID?) {
        guard let id = OwnerInbox.messageID(inPrompt: text), let message = inbox.message(id) else { return }
        if let reply = inbox.pendingReply(id) {
            inbox.setDelivery(id, reply: reply.id, "delivered")
        } else if message.isFromOwner, ["queued", "resumed", "resume_queued"].contains(message.delivery ?? "") {
            inbox.setDelivery(id, reply: nil, "delivered")
        }
        if let sessionID = sessionID ?? message.sessionID { inboxAwaiting[sessionID] = id }
        inboxChanged(added: nil)
    }

    // MARK: Answers (turn ends)

    /// On every status change: a Claude session whose turn just ended (`Stop`) and that owes the
    /// inbox an answer (a reply or message went in) or mirrors its answers has that turn read
    /// from its transcript.
    func watchInboxTurns(initial: Bool) {
        for session in deck.sessions where session.kind == .claude {
            let id = session.id
            guard let hook = hookStatuses[id], hook.event == "Stop", hook.updatedAt > (inboxStopSeen[id] ?? .distantPast) else { continue }
            inboxStopSeen[id] = hook.updatedAt
            guard !initial, inboxAwaiting[id] != nil || inbox.mirrored.contains(id) else { continue }
            guard let path = hook.transcriptPath ?? deck.transcriptPath(for: id) else { continue }
            readInboxTurn(id, path: path, attempt: 0)
        }
    }

    private func readInboxTurn(_ id: UUID, path: String, attempt: Int) {
        Task { @MainActor [weak self] in
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
            let turn = await Task.detached { OwnerInbox.lastTurn(in: ConversationLog.entries(of: URL(fileURLWithPath: path))) }.value
            guard let self else { return }
            // The transcript may lag behind the hook: try again a few times.
            guard let turn, turn.promptID != self.inboxTurnsRead[id] else {
                if attempt < 3 { self.readInboxTurn(id, path: path, attempt: attempt + 1) }
                return
            }
            self.inboxTurnEnded(id, turn: turn)
        }
    }

    /// A finished turn: the answer threads under the message it answers, or (mirror on, a turn
    /// the owner typed) becomes a message of its own.
    func inboxTurnEnded(_ sessionID: UUID, turn: OwnerInbox.Turn) {
        inboxTurnsRead[sessionID] = turn.promptID
        guard let session = deck.session(sessionID) else { return }
        let systemTexts = [continueMessageText()]
        let ownerTurn = OwnerInbox.isOwnerTurn(prompt: turn.prompt, agentKeys: agentTypedPrompts[sessionID] ?? [], systemTexts: systemTexts)
        // Only the marked prompt names the message: an unmarked turn is never taken for an answer.
        if let target = OwnerInbox.messageID(inPrompt: turn.prompt), let message = inbox.message(target) {
            if inboxAwaiting[sessionID] == target { inboxAwaiting[sessionID] = nil }
            let answers = inbox.unansweredOwnerReply(target)?.id
            inbox.addReply(message.id, InboxReply(from: .session, text: turn.answer, answers: answers))
            inboxChanged(added: nil)
            logAgent(session.name, inbound: true, "inbox \(message.id): the session answered (\(turn.answer.count) chars)")
            return
        }
        guard inbox.mirrored.contains(sessionID), ownerTurn else { return }
        let message = newInboxMessage(kind: .mirror, session: session, title: OwnerInbox.title(from: turn.answer), body: turn.answer, needsAction: false)
        logAgent(session.name, inbound: true, "inbox \(message.id): mirrored the answer to your turn")
    }

    // MARK: Kept on disk (Application Support/inbox.json)

    var inboxURL: URL {
        DeckDataStore.default().url.deletingLastPathComponent().appending(path: "inbox.json")
    }

    func loadInbox() {
        if let data = StoreSafety.read(inboxURL) {
            do {
                inbox = try JSONDecoder().decode(InboxBook.self, from: data)
                // Entries it couldn't read are skipped: the file as it was stays beside it.
                if StoreSafety.count(of: "messages", in: data) > inbox.messages.count {
                    StoreSafety.keepCopy(of: inboxURL, reason: "unreadable")
                    logAgent("ClaudeDeck", inbound: false, "inbox.json: some messages couldn't be read; a copy was kept", ok: false)
                }
                inbox.prune()
            } catch {
                StoreSafety.keepCopy(of: inboxURL, reason: "unreadable")
                logAgent("ClaudeDeck", inbound: false, "couldn't read inbox.json (a copy was kept): \(error.localizedDescription)", ok: false)
            }
        }
        inboxLoaded = true
        importRecoveredInbox()
        settleRepliedOnce()
    }

    /// 0.6.56: a reply now settles an open needs-action message. Those the owner had already
    /// replied to before are marked done once (their sessions already have the reply).
    private func settleRepliedOnce() {
        let key = "inbox.repliedSettled.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let ids = inbox.messages.filter { $0.isOpen && $0.replies.contains { $0.from == .owner } }.map(\.id)
        guard !ids.isEmpty else { return }
        for id in ids { inbox.setDone(id, true) }
        reconcilePortfolio()
        saveInbox()
        logAgent("ClaudeDeck", inbound: false, "inbox: \(ids.count) messages the owner had replied to marked done")
    }

    /// `inbox-recovered.json` beside inbox.json (messages rebuilt after a loss): its messages
    /// the inbox doesn't have yet are added, by date; then the file is renamed so it runs once.
    private func importRecoveredInbox() {
        let url = inboxURL.deletingLastPathComponent().appending(path: "inbox-recovered.json")
        guard let data = try? Data(contentsOf: url), let recovered = try? JSONDecoder().decode(InboxBook.self, from: data) else { return }
        let added = inbox.merge(recovered.messages)
        StoreSafety.retire(url, as: "imported")
        logAgent("ClaudeDeck", inbound: false, "inbox: \(added) recovered messages added")
        if added > 0 { saveInbox() }
    }

    /// Saved at once (posts are rare and small): one posted just before quitting stays.
    func inboxChanged(added: InboxMessage?) {
        reconcilePortfolio() // a wait on a message marked done closes
        onInboxChanged?(added)
        onCountsChanged?() // the dock badge
        saveInbox()
    }

    private func saveInbox() {
        guard inboxLoaded else { return }
        do {
            try JSONEncoder().encode(inbox).write(to: inboxURL, options: .atomic)
        } catch {
            logAgent("ClaudeDeck", inbound: false, "couldn't save the inbox: \(error.localizedDescription)", ok: false)
        }
    }

    // MARK: The phone (RemoteController)

    /// `RemoteSnapshot.inbox`: the newest messages, the read mark and the counts the phone shows.
    func remoteInbox() -> RemoteInbox {
        let page = RemoteInbox.window(inbox)
        let entries = InboxTimeline.entries(messages: inbox.messages, decisions: decisions.decisions)
        let claude = deck.sessions.filter { $0.kind == .claude }.map(\.id)
        return RemoteInbox(page: page, seenUntil: inbox.seenUntil, unread: InboxTimeline.unreadCount(entries, seenUntil: inbox.seenUntil),
                           badge: ownerWaitingCount, mirrored: inbox.mirrored.filter { deck.session($0) != nil }.sorted { $0.uuidString < $1.uuidString },
                           defaultTarget: defaultInboxTarget, targets: claude,
                           noReply: page.messages.filter { inboxReplyBlocker($0) != nil }.map(\.id),
                           openMessages: inboxBadgeCount)
    }

    /// A reply from the phone: nil once it went, else why not (the Mac's words).
    func phoneInboxReply(_ id: String, text: String) -> String? {
        guard let message = inbox.message(id) else { return String(localized: "The reply couldn't be sent.") }
        if let blocker = inboxReplyBlocker(message) { return blocker }
        return replyToInbox(id, text: text, from: "from the phone") ? nil : String(localized: "The reply couldn't be sent.")
    }

    /// A new message from the phone: its id, or why not. The target becomes the last one written to.
    func phoneInboxCompose(to sessionID: UUID, text: String) -> (id: String?, error: String?) {
        guard deck.session(sessionID)?.kind == .claude else { return (nil, String(localized: "Choose a Claude session to write to.")) }
        guard let id = composeInbox(to: sessionID, text: text, from: "from the phone") else {
            return (nil, String(localized: "The reply couldn't be sent."))
        }
        inboxUI.lastTarget = sessionID
        return (id, nil)
    }

    // MARK: Showing it

    /// The inbox in the main window (Inbox mode unless Both is on), scrolled to `entry`.
    func showOwnerInbox(scrollTo entry: String? = nil) {
        if inboxUI.mainMode == .sessions { inboxUI.mainMode = .inbox }
        if let entry {
            // A filter or a search mustn't hide it.
            inboxUI.filter = InboxFilter()
            inboxUI.searching = false
            revealOutsideCurrentProject(entry)
            inboxUI.scrollRequest = InboxScrollRequest(id: entry)
        }
        showMainWindow()
    }

    /// An OwnerLink (`claudedeck://inbox|decision|wait/<id>`, or a bare id ⌘-clicked): the inbox at
    /// the message, Your Decisions at the decision, the Portfolio at the wait's app.
    func open(_ link: OwnerLink) {
        switch link {
        case .inbox(let id):
            showOwnerInbox(scrollTo: inbox.messages.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.id ?? id)
        case .decision(let id):
            showDecisions(decisions.decisions.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.id ?? id)
        case .wait(let id):
            if let card = portfolioCardID(forWait: id) {
                showPortfolio()
                portfolioUI.filter = .apps
                portfolioUI.selected = card
            } else {
                showPortfolio(waitingOnYou: true)
            }
        }
    }

    /// "This Project" mustn't hide an entry asked for from elsewhere (a notification, the open
    /// list): it switches to every project when the entry belongs to another one.
    func revealOutsideCurrentProject(_ entry: String) {
        guard inboxUI.followCurrentProject else { return }
        let project = inbox.messages.first { $0.id == entry }?.project
            ?? decisions.decisions.first { $0.id == entry }?.project
        if let project, project.caseInsensitiveCompare(inboxCurrentProject ?? "") != .orderedSame {
            inboxUI.followCurrentProject = false
        }
    }
}
