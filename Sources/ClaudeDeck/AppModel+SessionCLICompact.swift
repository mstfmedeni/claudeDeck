import ClaudeDeckCore
import Foundation

/// `claudedeck compact [ID|self]`: `/compact` is typed into a Claude session, the way the owner
/// would. A session compacts itself when its context runs low (after updating docs/HANDOFF.md),
/// and a lead may compact the sessions it started (`mayCompact`: the `close` chain). For itself,
/// and for a session that is working, it waits until the current turn is over (`compactLimit`,
/// then it is given up, logged) and its background agents are done (`compactHold`); a session waiting on a permission or a question is `409 blocked`.
/// Needs only the session CLI (no setting); every compact goes to the Activity Log.
/// Contract: docs/agents.md.
extension AppModel {
    func cliCompact(_ caller: UUID, ref: String, json: Bool) -> AgentHTTPResponse {
        let callerName = deck.session(caller)?.name ?? "claudedeck"
        let target: DeckSession
        switch cliCloseTarget(ref, caller: caller) {
        case .failure(let refusal): return refusal.response
        case .success(let session): target = session
        }
        let id = target.id
        let label = id == caller ? "self" : "· \(target.name)"
        switch SessionCLI.mayCompact(caller: caller, target: id, targetKind: target.kind,
                                     startedBy: startedByMap(), openedBy: openedByMap()) {
        case .allowed:
            break
        case .notClaude:
            return SessionCLI.failure(400, "not_claude", exit: .usage)
        case .notYours:
            logAgent(callerName, inbound: true, "claudedeck compact \(label): refused (not started by this session)", ok: false)
            return SessionCLI.failure(403, "not_yours", exit: .refused)
        }
        // Watched read-only in another app's session helper: it can't be typed into from here.
        if terminals.readOnlySessions.contains(id) {
            logAgent(callerName, inbound: true, "claudedeck compact \(label): refused (read-only)", ok: false)
            return SessionCLI.failure(409, "read_only", exit: .failed)
        }
        guard terminals.isRunning(id) else {
            logAgent(callerName, inbound: true, "claudedeck compact \(label): refused (not running)", ok: false)
            return SessionCLI.failure(409, "not_running", exit: .failed)
        }
        if switchingAccounts.contains(id) || accountSwitchPending(id) {
            logAgent(callerName, inbound: true, "claudedeck compact \(label): refused (switching account)", ok: false)
            return SessionCLI.failure(409, "switching_account", exit: .failed)
        }
        // One deferred `/compact` per session is enough.
        if cliCompactsPending.contains(id) {
            return compactingAnswer(id, pending: true, toSelf: id == caller, json: json)
        }

        // Itself: the caller is inside this very command, so its turn can't be over yet.
        if id == caller {
            logAgent(callerName, inbound: true, "claudedeck compact self: compacts once the current turn is over")
            compactLater(id, name: target.name, by: callerName, requestedAt: Date())
            return compactingAnswer(id, pending: true, toSelf: true, json: json)
        }
        switch SessionCLI.compactTiming(cliProgress(id)) {
        case .blocked:
            logAgent(callerName, inbound: true, "claudedeck compact \(label): refused (waits on a permission or a question)", ok: false)
            return SessionCLI.failure(409, "blocked", exit: .blocked)
        case .afterTurn:
            logAgent(callerName, inbound: true, "claudedeck compact \(label): compacts once its current turn is over")
            compactLater(id, name: target.name, by: callerName, requestedAt: Date())
            return compactingAnswer(id, pending: true, toSelf: false, json: json)
        case .now where SessionCLI.compactHold(hookStatuses[id]?.backgroundTasks, heldFor: 0) != nil:
            logAgent(callerName, inbound: true, "claudedeck compact \(label): compacts once its background work is done")
            // Idle already: it needn't go idle again first.
            compactLater(id, name: target.name, by: callerName, requestedAt: .distantPast)
            return compactingAnswer(id, pending: true, toSelf: false, json: json)
        case .now:
            logAgent(callerName, inbound: true, "claudedeck compact \(label): /compact typed")
            // Right away, so a `wait` that follows doesn't see the idle from before the typing.
            cli.sentAt[id] = Date()
            Task { @MainActor [weak self] in await self?.compactThenContinue(id, name: target.name, by: callerName) }
            return compactingAnswer(id, pending: false, toSelf: false, json: json)
        }
    }

    private func compactingAnswer(_ id: UUID, pending: Bool, toSelf isSelf: Bool, json: Bool) -> AgentHTTPResponse {
        if pending, let hold = SessionCLI.compactHold(hookStatuses[id]?.backgroundTasks, heldFor: 0) {
            let body = SessionCLICompacting(id: id, pending: true, waitingFor: hold.agents + hold.others)
            return SessionCLI.answer(200, body, text: hold.text, exit: .ok, json: json)
        }
        let text = pending ? (isSelf ? "compacting after this turn" : "compacting after its turn") : "compacting"
        return SessionCLI.answer(200, SessionCLICompacting(id: id, pending: pending), text: text, exit: .ok, json: json)
    }

    /// Like `close self`: waits for the turn to end (a hook state newer than the request saying
    /// idle) and for its background work, then types `/compact`. Given up when the session ends or after `compactLimit` (logged).
    private func compactLater(_ id: UUID, name: String, by callerName: String, requestedAt: Date) {
        cliCompactsPending.insert(id)
        cliCompactsWaiting.insert(id)
        Task { @MainActor [weak self] in
            // Time for the HTTP answer to reach the command.
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            defer {
                self.cliCompactsPending.remove(id)
                self.cliCompactsWaiting.remove(id)
            }
            var deadline = ContinuousClock.now + .seconds(Int(SessionCLI.compactLimit))
            var heldSince: Date?
            var logged = false
            while ContinuousClock.now < deadline {
                guard self.terminals.isRunning(id), self.deck.session(id) != nil else {
                    self.logAgent(callerName, inbound: true, "claudedeck compact · \(name): given up, the session stopped", ok: false)
                    return
                }
                // Its agents are still at work: each one that finishes starts a turn, whose Stop
                // hook says what is left. That time doesn't count towards the turn's limit.
                if let hold = SessionCLI.compactHold(self.hookStatuses[id]?.backgroundTasks,
                                                     heldFor: heldSince.map { Date().timeIntervalSince($0) } ?? 0) {
                    let since = heldSince ?? Date()
                    heldSince = since
                    if !logged {
                        logged = true
                        self.logAgent(callerName, inbound: true, "claudedeck compact · \(name): \(hold.text)")
                    }
                    guard Date().timeIntervalSince(since) < SessionCLI.compactHoldLimit else {
                        self.logAgent(callerName, inbound: true, "claudedeck compact · \(name): given up, its agents didn't finish in \(Int(SessionCLI.compactHoldLimit / 3600)) hours", ok: false)
                        return
                    }
                    deadline = ContinuousClock.now + .seconds(Int(SessionCLI.compactLimit))
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                // Never in the middle of a move to another account: wait until it's back up.
                if !self.switchingAccounts.contains(id), !self.accountSwitchPending(id) {
                    let state = Self.stateName(self.status(of: id).display)
                    let progress = SessionCLI.claudeProgress(state: state, updatedAt: self.hookStatuses[id]?.updatedAt,
                                                             sentAt: requestedAt)
                    if progress == .finished(0) {
                        // From here on messages wait: `/compact` and the continue message go first.
                        self.cliCompactsWaiting.remove(id)
                        self.logAgent(callerName, inbound: true, "claudedeck compact · \(name): /compact typed after the turn")
                        await self.compactThenContinue(id, name: name, by: callerName)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            self.logAgent(callerName, inbound: true, "claudedeck compact · \(name): given up, the turn didn't end in \(Int(SessionCLI.compactLimit / 60)) minutes", ok: false)
        }
    }

    /// What a session hears once `claudedeck compact` has compacted it. Without it, a session that
    /// compacted itself mid-task sat at an empty prompt until someone wrote to it.
    static let afterCompactMessage = "[ClaudeDeck] Compaction finished. Re-read docs/HANDOFF.md (and docs/AGENDA.md) and continue your open task now. If nothing is open, say so in one line and stop as usual."

    /// `/compact`, then (once a hook newer than it says idle) the continue message.
    func compactThenContinue(_ id: UUID, name: String, by callerName: String) async {
        let sentAt = Date()
        await typeCompact(id)
        await waitUntilIdle(id, after: sentAt, timeout: .seconds(900))
        guard terminals.isRunning(id), hookStatuses[id].map({ $0.updatedAt > sentAt && $0.state == .idle }) == true,
              !status(of: id).display.isBlocked else {
            logAgent(callerName, inbound: true, "claudedeck compact · \(name): no continue message (compaction didn't finish idle)", ok: false)
            return
        }
        try? await Task.sleep(for: .seconds(1))
        await sendContinueMessage(id, message: Self.afterCompactMessage)
        logAgent(callerName, inbound: true, "claudedeck compact · \(name): compacted, told to continue from HANDOFF")
    }

    /// Types `/compact` into an idle Claude, after clearing a draft in the prompt: otherwise
    /// "/compact" would be appended to it and sent as a message.
    /// `wait` then counts it as working until Claude is idle again.
    func typeCompact(_ id: UUID) async {
        // A `send` still checking its text: clearDraft would wipe it if it sits in the box.
        for _ in 0..<40 where sendsConfirming.contains(id) { try? await Task.sleep(for: .milliseconds(500)) }
        await clearDraft(id)
        guard terminals.isRunning(id) else { return }
        cli.sentAt[id] = Date()
        terminals.type("/compact\r", into: id)
    }

    /// Empties the prompt without Ctrl+C (`SessionCLI.clearDraftKeys`), key by key so they aren't
    /// taken for a paste.
    func clearDraft(_ id: UUID) async {
        for key in SessionCLI.clearDraftKeys {
            terminals.type(key, into: id)
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(200))
    }
}
