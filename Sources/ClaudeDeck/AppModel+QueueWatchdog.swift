import ClaudeDeckCore
import Foundation

/// The queue watchdog: every 15 s the queues are drained again (so a 45 s "awaiting" expiry
/// takes effect without waiting for the next hook event), and a running Claude session whose
/// queue has gone 90 s without a delivery while its screen shows an empty, idle prompt box gets
/// its next message typed anyway (QueueWatchdog). Every rescue and every stuck queue it can't
/// rescue is written to the Activity Log.
extension AppModel {
    func startQueueWatchdog() {
        guard queueWatchdogTask == nil else { return }
        queueWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(QueueWatchdog.checkInterval))
                self?.checkQueues()
            }
        }
    }

    /// The last queued message (nothing behind it) still sits in the prompt box 45 s after it was
    /// typed: its Return was lost. Return once more.
    private func pressLostReturn(_ id: UUID, sentAt: Date) {
        guard (hookStatuses[id]?.updatedAt ?? .distantPast) < sentAt, terminals.isRunning(id),
              status(of: id).display.isBlocked == false, let typed = queueLastTyped[id],
              let rows = terminals.screenRows(id), QueueWatchdog.screen(lines: rows, typed: typed) == .holdsTyped else { return }
        terminals.type("\r", into: id)
        queueLastTyped[id] = nil
        let name = deck.session(id)?.name ?? id.uuidString
        logAgent("ClaudeDeck", inbound: false, "queue stuck \(Int(Date().timeIntervalSince(sentAt))) s in \(name): its last message sat in the prompt box (Return lost) → pressed Return", ok: false)
    }

    /// A queued message went in (drainQueues, deliverOwnerNow).
    func queueDelivered(_ text: String, into id: UUID) {
        queueDeliveredAt[id] = Date()
        queueLastTyped[id] = text
        queueStuckLogged[id] = nil
    }

    func checkQueues() {
        let now = Date()
        for (id, sentAt) in queueAwaiting {
            // A message that went in after the last one queued: drainQueues only clears this for
            // sessions that still have a queue, and readyForInput (an account's way home) waits on it.
            if (hookStatuses[id]?.updatedAt ?? .distantPast) > sentAt || now.timeIntervalSince(sentAt) > 45 {
                if deck.session(id)?.queue.isEmpty != false { pressLostReturn(id, sentAt: sentAt) }
                if (hookStatuses[id]?.updatedAt ?? .distantPast) > sentAt || now.timeIntervalSince(sentAt) > QueueWatchdog.stuckAfter {
                    queueAwaiting[id] = nil
                }
            }
        }
        drainQueues()
        for session in deck.sessions where session.kind == .claude && !session.queue.isEmpty {
            let id = session.id
            guard terminals.isRunning(id), let head = session.queue.first, let rows = terminals.screenRows(id) else { continue }
            let hook = hookStatuses[id]
            let starting = launchedAt[id].map { (hook?.updatedAt ?? .distantPast) < $0 } ?? false
            let held = starting || switchingAccounts.contains(id) || pendingAccountMoves.contains(id) || restartingSessions.contains(id)
                || compactionUnderway(id) || sendsConfirming.contains(id)
            let facts = QueueWatchdog.Facts(
                hookState: status(of: id).display.activityValue, hookUpdatedAt: hook?.updatedAt,
                awaitingSince: queueAwaiting[id], lastDelivery: queueDeliveredAt[id] ?? launchedAt[id],
                oldestQueuedAt: head.createdAt, held: held,
                screen: QueueWatchdog.screen(lines: rows, typed: queueLastTyped[id]))
            let name = session.name
            switch QueueWatchdog.decide(facts) {
            case .wait:
                continue
            case .stuck(let stuckFor, let reason):
                guard queueStuckLogged[id] != head.id else { continue }
                queueStuckLogged[id] = head.id
                logAgent("ClaudeDeck", inbound: false, "queue stuck \(Int(stuckFor)) s in \(name): \(reason) → waiting", ok: false)
            case .pressReturn(let stuckFor, let reason):
                terminals.type("\r", into: id)
                queueDeliveredAt[id] = Date()
                logAgent("ClaudeDeck", inbound: false, "queue stuck \(Int(stuckFor)) s in \(name): \(reason) → pressed Return", ok: false)
            case .deliver(let stuckFor, let reason):
                // Stale flags that kept drainQueues from sending.
                queueAwaiting[id] = nil
                // On a used-up account while another has room: it moves first, as in drainQueues.
                if holdForAccountMove(id) {
                    logAgent("ClaudeDeck", inbound: false, "queue stuck \(Int(stuckFor)) s in \(name): \(reason) → moving accounts first", ok: false)
                    continue
                }
                mutate(userInitiated: false) { $0.updateSession(id) { $0.queue.removeFirst() } }
                queueAwaiting[id] = Date()
                queueDelivered(head.text, into: id)
                // Typed directly: the hook may still say "running", which typePrompt's caller
                // checks would wait on; the screen showed an empty, idle prompt box.
                terminals.type(head.text + "\r", into: id)
                markSeen(id)
                queuedMessageTyped(head.text, into: id)
                logAgent("ClaudeDeck", inbound: false, "queue stuck \(Int(stuckFor)) s in \(name): \(reason) → delivered", ok: false)
            }
        }
    }
}
