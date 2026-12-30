import ClaudeDeckCore
import Foundation

/// Live auto-compact (`LiveCompact`): when a running Claude session's turn ends with its context
/// over the threshold (Settings › Sessions, the project's `preset set --compact-at`, or the
/// built-in list of standing agents), ClaudeDeck asks it to update docs/HANDOFF.md (only when
/// its folder has docs/ or a HANDOFF.md), then types `/compact` and the continue message, as
/// `claudedeck compact self` does. Once per crossing. Contract: docs/agents.md.
extension AppModel {
    /// The threshold for a session (0: off).
    func liveCompactThreshold(for session: DeckSession) -> Int {
        guard session.kind == .claude, let project = deck.project(session.projectID) else { return 0 }
        return LiveCompact.threshold(projectName: project.name, presetCompactAt: cliPreset(for: project.id)?.compactAt,
                                     global: deck.settings.liveCompactTokens)
    }

    /// Nothing else is typing into it (nor checking a sent text), nobody waits on it, and it is up.
    private func liveCompactMayType(_ id: UUID) -> Bool {
        terminals.isRunning(id) && !terminals.readOnlySessions.contains(id)
            && !cliCompactsPending.contains(id) && !switchingAccounts.contains(id) && !accountSwitchPending(id)
            && !resumeTyping.contains(id) && !pendingCompact.contains(id) && !pendingContinue.contains(id)
            && !cliExiting.contains(id) && !remoteControlOffPending.contains(id) && !sendsConfirming.contains(id)
            && !status(of: id).display.isBlocked
            && SessionCLI.compactHold(hookStatuses[id]?.backgroundTasks, heldFor: 0) == nil
    }

    /// Called for a `Stop` hook (a turn ended idle). Reads the context size off the main actor,
    /// at most once per turn end.
    func checkLiveCompact(_ id: UUID, hook: HookStatus) {
        guard let session = deck.session(id), session.kind == .claude else { return }
        if let checked = liveCompactCheckedAt[id], checked >= hook.updatedAt { return }
        liveCompactCheckedAt[id] = hook.updatedAt
        let threshold = liveCompactThreshold(for: session)
        guard threshold > 0, !liveCompactReading.contains(id) else { return }
        // A skipped check leaves the session armed: the next turn end looks again.
        guard liveCompactMayType(id), let path = hook.transcriptPath ?? deck.transcriptPath(for: id) else { return }
        liveCompactReading.insert(id)
        let url = URL(fileURLWithPath: path)
        Task { @MainActor [weak self] in
            let tokens = await Task.detached { Transcript.contextTokens(of: url) }.value
            guard let self else { return }
            self.liveCompactReading.remove(id)
            guard let tokens else { return }
            let decision = LiveCompact.decide(tokens: tokens, threshold: threshold, armed: !self.liveCompactDisarmed.contains(id))
            guard decision.fire else {
                if decision.armed { self.liveCompactDisarmed.remove(id) }
                return
            }
            // Still the same idle turn end, and still free to type into.
            guard self.hookStatuses[id]?.updatedAt == hook.updatedAt, self.hookStatuses[id]?.state == .idle,
                  self.liveCompactMayType(id), let session = self.deck.session(id) else { return }
            self.liveCompactDisarmed.insert(id)
            self.runLiveCompact(id, session: session, tokens: tokens, threshold: threshold)
        }
    }

    /// HANDOFF message (when the folder keeps one), then `/compact` and the continue message.
    /// `cliCompactsPending` holds for the whole of it, so `claudedeck compact` and the next turn
    /// end's check leave it alone.
    private func runLiveCompact(_ id: UUID, session: DeckSession, tokens: Int, threshold: Int) {
        let name = session.name
        let folder = session.workingDirectory ?? deck.project(session.projectID)?.path
        cliCompactsPending.insert(id)
        logAgent("ClaudeDeck", inbound: false, "auto-compact · \(name): context \(LiveCompact.label(tokens)) > \(LiveCompact.label(threshold))")
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.cliCompactsPending.remove(id) }
            if let folder, await Task.detached(operation: { LiveCompact.hasHandoff(in: folder) }).value {
                await self.clearDraft(id)
                let sentAt = Date()
                self.cli.sentAt[id] = sentAt
                await self.sendContinueMessage(id, message: LiveCompact.handoffMessage(tokens: tokens, threshold: threshold))
                await self.waitUntilIdle(id, after: sentAt, timeout: .seconds(600))
                guard self.terminals.isRunning(id), self.hookStatuses[id].map({ $0.updatedAt > sentAt && $0.state == .idle }) == true,
                      !self.status(of: id).display.isBlocked, !self.switchingAccounts.contains(id), !self.accountSwitchPending(id) else {
                    self.logAgent("ClaudeDeck", inbound: false, "auto-compact · \(name): given up (the HANDOFF turn didn't end idle)", ok: false)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            await self.compactThenContinue(id, name: name, by: "ClaudeDeck")
        }
    }
}
