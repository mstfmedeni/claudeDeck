import ClaudeDeckCore
import Foundation

/// The prompt queue: messages for a Claude session that go in one per turn, when it's the user's
/// turn ("your turn"), oldest first. Kept in the deck, so the Mac and remotes see the same queue.
extension AppModel {
    /// A message for the queue. It's the user's turn already and nothing is queued: it goes in now.
    func enqueue(_ id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, deck.session(id)?.kind == .claude else { return }
        mutate(userInitiated: false) { $0.updateSession(id) { $0.queue.append(QueuedPrompt(text: trimmed)) } }
        drainQueues()
    }

    /// The owner's words (an inbox reply or message, a decision's answer, a done mark) go in at
    /// once, also while Claude is working: Claude Code takes text typed during a turn into that
    /// turn at its next step, so the agent reads it within moments instead of after its whole
    /// task. Only a prompt or question on screen, a stopped or just-started process, a compaction
    /// or an account move keep it in the queue. "delivered" or "queued".
    func deliverOwnerNow(_ id: UUID, text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, deck.session(id)?.kind == .claude else { return "queued" }
        let starting = launchedAt[id].map { (hookStatuses[id]?.updatedAt ?? .distantPast) < $0 } ?? false
        guard terminals.isRunning(id), !starting, !status(of: id).display.isBlocked,
              !compactionUnderway(id), !holdForAccountMove(id) else {
            enqueue(id, text: trimmed)
            return "queued"
        }
        // Holds the queue's next message until Claude has taken this one (drainQueues).
        queueAwaiting[id] = Date()
        queueDelivered(trimmed, into: id)
        terminals.type(trimmed + "\r", into: id)
        markSeen(id)
        queuedMessageTyped(trimmed, into: id)
        return "delivered"
    }

    /// Why Send Now / Send All can't type into the session right now (nil: it can). The queue
    /// keeps the messages meanwhile: not into a stopped session, a prompt or question on screen,
    /// a compaction (its clearDraft would wipe the text) or a move to another account.
    func queueSendBlocker(_ id: UUID) -> String? {
        switch queueSendBlock(id) {
        case nil: return nil
        case .notRunning: return String(localized: "This session isn't running.")
        case .starting: return String(localized: "It is still starting; the queue goes in once it's ready.")
        case .promptOnScreen: return String(localized: "Answer the prompt on screen first.")
        case .compacting: return String(localized: "It is compacting; the queue goes in after that.")
        case .confirmingSend: return String(localized: "The last message is still going in; try again in a moment.")
        case .movingAccount: return String(localized: "It is moving to another account; the queue goes in after that.")
        }
    }

    /// Why Send Now / Send All can't type into `id` right now (nil: they can).
    func queueSendBlock(_ id: UUID) -> QueueSendBlock? {
        let starting = launchedAt[id].map { (hookStatuses[id]?.updatedAt ?? .distantPast) < $0 } ?? false
        let block = QueueSendBlock.of(running: terminals.isRunning(id), starting: starting,
                                      promptOnScreen: status(of: id).display.isBlocked, compacting: compactionUnderway(id),
                                      confirmingSend: sendsConfirming.contains(id), movingAccount: pendingAccountMoves.contains(id) || switchingAccounts.contains(id))
        return block
    }

    func queueAction(_ id: UUID, prompt: UUID, action: QueueAction) {
        guard let session = deck.session(id) else { return }
        guard QueueSendBlock.allows(action, while: queueSendBlock(id)) else { return }
        let result = session.queue.applying(action, to: prompt)
        mutate(userInitiated: false) { $0.updateSession(id) { $0.queue = result.queue } }
        guard let sent = result.sent else { return }
        let queuedBefore = deck.session(id)?.queue.count ?? 0
        guard typePrompt(sent.text, into: id) == nil,
              // typePrompt put it back in the queue (an account move it started): not delivered yet.
              (deck.session(id)?.queue.count ?? 0) <= queuedBefore else { return }
        // Send All: each message's inbox post or decision is marked delivered.
        let parts = action == .sendAll ? session.queue.map(\.text) : [sent.text]
        for text in parts { queuedMessageTyped(text, into: id) }
    }

    /// A queued owner's answer went into its session: the decision says "delivered" instead of
    /// staying "queued" (`claudedeck decision get`, the Decisions screen).
    func queuedMessageTyped(_ text: String, into session: UUID? = nil) {
        if OwnerInbox.messageID(inPrompt: text) != nil { inboxTextTyped(text, into: session) }
        guard let id = Decisions.decisionID(inMessage: text), let decision = decisions.decision(id),
              ["queued", "resumed", "resume_queued"].contains(decision.delivery ?? "") else { return }
        decisions.setDelivery(id, "delivered")
        decisionsChanged(added: nil)
    }

    /// Sends the next queued message of each session whose turn it is. Called on every status
    /// change and every 15 s (the queue watchdog); a message that went in holds the next one until
    /// a hook event follows it (or 45 s pass, in case it never showed as working).
    func drainQueues() {
        for session in deck.sessions where !session.queue.isEmpty && session.kind == .claude {
            let id = session.id
            guard terminals.isRunning(id) else { continue }
            // Being moved to another account: once it is back and has started up.
            if switchingAccounts.contains(id) || pendingAccountMoves.contains(id) { continue }
            // Compacting (its clearDraft would wipe the text, Claude Code ignores it), or a send's
            // text is still being checked: after that.
            if compactionUnderway(id) || sendsConfirming.contains(id) { continue }
            if let launched = launchedAt[id], (hookStatuses[id]?.updatedAt ?? .distantPast) < launched { continue }
            let display = status(of: id).display
            if let sentAt = queueAwaiting[id] {
                // Any hook event after the message went in means Claude took it (or restarted):
                // a short turn's UserPromptSubmit and Stop can land between two status reads, so
                // "running" may never be seen and the session is idle again by the next read.
                let hookSince = (hookStatuses[id]?.updatedAt ?? .distantPast) > sentAt
                if hookSince || display.isRunning || display.isBlocked || Date().timeIntervalSince(sentAt) > 45 {
                    queueAwaiting[id] = nil
                } else {
                    continue
                }
            }
            // Claude Code's "belongs to another account" dialog: answered first (its Return is Exit).
            if resolveAccountDialog(id) { continue }
            guard display.isIdle, let next = session.queue.first else { continue }
            // The last message still sits in the prompt box (its Return was lost): typing the next
            // one would join them. The queue watchdog presses Return for it.
            if let rows = terminals.screenRows(id), QueueWatchdog.screen(lines: rows, typed: queueLastTyped[id]) == .holdsTyped { continue }
            // On a used-up account while another has room: it moves first (AppModel+Accounts).
            if holdForAccountMove(id) { continue }
            mutate(userInitiated: false) { $0.updateSession(id) { $0.queue.removeFirst() } }
            queueAwaiting[id] = Date()
            queueDelivered(next.text, into: id)
            if typePrompt(next.text, into: id) == nil {
                queuedMessageTyped(next.text, into: id)
                // The first message after a move: typed again if it never shows up (retryKicks).
                if deliveryMoved.remove(id) != nil { pendingKicks[id] = PendingKick(message: next.text, sentAt: Date(), attempts: 1) }
            }
        }
    }

    /// Types a message and presses Return (Claude Code queues it itself while working). Returns
    /// why not: the session isn't running, or a permission prompt / question is on screen.
    @discardableResult
    func typePrompt(_ text: String, into id: UUID) -> String? {
        guard terminals.isRunning(id) else { return String(localized: "This session isn't running.") }
        guard !status(of: id).display.isBlocked else { return String(localized: "Answer the prompt on screen first.") }
        // Its account is used up and another has room: it moves first, the message goes into its
        // queue and in once it is back.
        if deck.session(id)?.kind == .claude, holdForAccountMove(id) {
            mutate(userInitiated: false) { $0.updateSession(id) { $0.queue.append(QueuedPrompt(text: text)) } }
            markSeen(id)
            return nil
        }
        // Claude Code's "belongs to another account" dialog: answered, and the text waits in the
        // queue (typed now, its Return would pick Exit Claude Code).
        if deck.session(id)?.kind == .claude, resolveAccountDialog(id) {
            mutate(userInitiated: false) { $0.updateSession(id) { $0.queue.append(QueuedPrompt(text: text)) } }
            markSeen(id)
            return nil
        }
        terminals.type(text + "\r", into: id)
        markSeen(id)
        return nil
    }
}
