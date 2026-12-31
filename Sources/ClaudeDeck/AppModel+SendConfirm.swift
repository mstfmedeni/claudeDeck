import ClaudeDeckCore
import Foundation

/// `claudedeck send --enter` into a Claude session: held while the session compacts, and checked
/// against its transcript after typing (SendConfirm, docs/agents.md "Delivery check").
extension AppModel {
    /// ClaudeDeck is compacting the session (`claudedeck compact`, auto-compact and its HANDOFF
    /// turn, the compact and continue after an automatic resume), or a `/compact` is running.
    /// Text typed now would be wiped by `clearDraft` or ignored by Claude Code: it waits in the queue.
    func compactionUnderway(_ id: UUID) -> Bool {
        if (cliCompactsPending.contains(id) && !cliCompactsWaiting.contains(id)) || resumeTyping.contains(id) { return true }
        let hook = hookStatuses[id]
        return SendConfirm.hookCompacting(event: hook?.event, state: hook?.state, detail: hook?.detail,
                                          updatedAt: hook?.updatedAt, now: Date())
    }

    /// The transcript's size now, to read only what is appended after typing.
    func transcriptMark(_ id: UUID) -> (url: URL, offset: UInt64)? {
        guard let path = hookStatuses[id]?.transcriptPath ?? deck.transcriptPath(for: id) else { return nil }
        let url = URL(fileURLWithPath: path)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
        return (url, size)
    }

    /// After `text` (with Return) was typed at `sentAt`: waits up to `SendConfirm.window` for the
    /// transcript to record it, pressing Return again while it sits in the prompt box. Not taken:
    /// cleared out of the box and queued, or `.unconfirmed` when the session moved on meanwhile.
    /// While it runs, ClaudeDeck doesn't compact the session (its `clearDraft` would wipe the text).
    func confirmTyped(_ text: String, into id: UUID, mark: (url: URL, offset: UInt64)?, sentAt: Date, sender: String) async -> SendConfirm.Outcome {
        guard let mark else { return .unchecked }
        sendsConfirming.insert(id)
        defer { sendsConfirming.remove(id) }
        let deadline = sentAt.addingTimeInterval(SendConfirm.window)
        var lastReturn = sentAt
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(400))
            guard terminals.isRunning(id) else { return .unconfirmed }
            if await Self.transcript(mark.url, after: mark.offset, records: text) { return .confirmed }
            // A prompt or question on screen: Return would pick its first option.
            if Date().timeIntervalSince(lastReturn) >= SendConfirm.returnEvery, !status(of: id).display.isBlocked,
               let rows = terminals.screenRows(id), SendConfirm.holds(text, screen: rows) {
                terminals.type("\r", into: id)
                lastReturn = Date()
            }
        }
        if await Self.transcript(mark.url, after: mark.offset, records: text) { return .confirmed }
        let holds = terminals.screenRows(id).map { SendConfirm.holds(text, screen: $0) } ?? false
        let movedOn = (hookStatuses[id]?.updatedAt ?? .distantPast) > sentAt
        let outcome = SendConfirm.afterWindow(holdsText: holds, sessionMovedOn: movedOn)
        let name = deck.session(id)?.name ?? id.uuidString
        switch outcome {
        case .queued:
            if holds { await clearDraft(id) }
            enqueue(id, text: text)
            logAgent(sender, inbound: true, "claudedeck send · \(name): not taken in \(Int(SendConfirm.window)) s"
                     + (holds ? " (sat in the prompt box)" : " (gone, nothing ran)") + " → queued", ok: false)
        case .unconfirmed:
            logAgent(sender, inbound: true, "claudedeck send · \(name): typed, not in its transcript after \(Int(SendConfirm.window)) s (exit 7)", ok: false)
        case .confirmed, .unchecked:
            break
        }
        return outcome
    }

    /// Reads what was appended to the transcript after `offset`, off the main actor.
    nonisolated static func transcript(_ url: URL, after offset: UInt64, records text: String) async -> Bool {
        await Task.detached {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.readToEnd(), !data.isEmpty else { return false }
            return SendConfirm.recorded(text, in: String(decoding: data, as: UTF8.self))
        }.value
    }
}
