import Foundation

/// Who ended a Claude session's process last: a session's `claudedeck close` (`agent`), or the
/// owner (End Session, `/exit` typed in the pane, the process ending by itself). Cleared on every
/// start. Only `agent` stops are resumed automatically when a message or an answer arrives.
public enum SessionStopper: String, Codable, Sendable, Equatable {
    /// A session's `close` (e.g. `close self --keep`).
    case agent
    /// The owner's Stop.
    case owner
    /// It ended by itself or without saying who (a crash, `/exit`, the process gone): stays
    /// stopped like the owner's, except a shared project's session, which a message resumes.
    case exited
}

/// What's left of a Claude session a session removed from the deck (`close --remove`, `remove`,
/// or `close` with "Closed sessions are removed from the list"): enough to put it back and
/// `claude --resume` its conversation with the same ClaudeDeck id (`claudedeck resume`). Kept in
/// deck.json for `SessionCLI.tombstoneKeep` (30 days).
public struct SessionTombstone: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var projectID: UUID
    public var name: String
    public var claudeSessionID: String
    public var transcriptPath: String?
    public var workingDirectory: String?
    public var worktreeName: String?
    public var startedBy: UUID?
    public var launchOptions: ClaudeLaunchOptions?
    public var account: String?
    public var accountPinned: Bool
    public var accountChoice: String?
    public var stoppedBy: SessionStopper?
    public var removedAt: Date

    /// Only a Claude session with a known conversation leaves one.
    public init?(_ session: DeckSession, removedAt: Date = Date()) {
        guard session.kind == .claude, let sid = session.claudeSessionID, !sid.isEmpty else { return nil }
        id = session.id
        projectID = session.projectID
        name = session.name
        claudeSessionID = sid
        transcriptPath = session.transcriptPath
        workingDirectory = session.workingDirectory
        worktreeName = session.worktreeName
        startedBy = session.startedBy
        launchOptions = session.launchOptions
        account = session.account
        accountPinned = session.accountPinned
        accountChoice = session.accountChoice
        stoppedBy = session.stoppedBy
        self.removedAt = removedAt
    }

    /// The deck entry it came from (not running, no pane).
    public func restored() -> DeckSession {
        var session = DeckSession(id: id, projectID: projectID, name: name, kind: .claude, claudeSessionID: claudeSessionID,
                                  isOpen: false, worktreeName: worktreeName)
        session.transcriptPath = transcriptPath
        session.workingDirectory = workingDirectory
        session.startedBy = startedBy
        session.launchOptions = launchOptions
        session.account = account
        session.accountPinned = accountPinned
        session.accountChoice = accountChoice
        session.stoppedBy = stoppedBy
        return session
    }
}

extension DeckData {
    /// Before a session removes `id` from the deck: its tombstone (Claude sessions with a
    /// conversation only), replacing an older one, and the old ones pruned.
    public mutating func addTombstone(for id: UUID, at now: Date = Date()) {
        guard let session = session(id), let tombstone = SessionTombstone(session, removedAt: now) else { return }
        removedSessions.removeAll { $0.id == id }
        removedSessions.append(tombstone)
        removedSessions = SessionCLI.pruneTombstones(removedSessions, now: now)
    }

    public func tombstone(_ id: UUID) -> SessionTombstone? {
        removedSessions.first { $0.id == id }
    }

    /// Whether a removed session can come back with its conversation: its project is still in
    /// the deck and `claude --resume` would find its transcript (`resumableID`).
    public func tombstoneResumable(_ id: UUID, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard let tombstone = tombstone(id), project(tombstone.projectID) != nil, session(id) == nil else { return false }
        var probe = self
        probe.sessions = [tombstone.restored()]
        return probe.resumableID(for: id, fileExists: fileExists) != nil
    }

    /// Puts a removed session back in the deck (stopped, no pane); nil when its project is gone.
    @discardableResult
    public mutating func restoreTombstone(_ id: UUID) -> DeckSession? {
        guard let tombstone = tombstone(id), project(tombstone.projectID) != nil, session(id) == nil else { return nil }
        removedSessions.removeAll { $0.id == id }
        let session = tombstone.restored()
        sessions.append(session)
        return session
    }
}

extension SessionCLI {
    /// How long a removed session stays restorable.
    public static let tombstoneKeep: TimeInterval = 30 * 24 * 3600
    /// The most kept (the newest win).
    public static let maxTombstones = 200

    /// Older than `tombstoneKeep` go; at most `maxTombstones`, the newest.
    public static func pruneTombstones(_ list: [SessionTombstone], now: Date = Date()) -> [SessionTombstone] {
        let kept = list.filter { now.timeIntervalSince($0.removedAt) < tombstoneKeep }
        guard kept.count > maxTombstones else { return kept }
        return Array(kept.sorted { $0.removedAt < $1.removedAt }.suffix(maxTombstones))
    }

    // MARK: Resuming

    public enum ResumeCheck: Equatable, Sendable {
        case allowed
        /// "Sessions may add projects and start Claude sessions" is off (`403 setting_off`).
        case settingOff
        /// The owner's session, or one another session started (`403 not_yours`).
        case notYours
        /// A plain terminal (`400 not_claude`; `restart` is for those).
        case notClaude
        /// Its process runs (`409 running`); the caller itself always does.
        case running
        /// No conversation `claude --resume` could find (`409 not_resumable`).
        case notResumable
        /// A shared project's session the caller didn't start, which the owner stopped
        /// (`403 owner_stopped`): only the owner resumes it.
        case ownerStopped

        public var response: AgentHTTPResponse? {
            switch self {
            case .allowed: nil
            case .settingOff: failure(403, "setting_off", exit: .refused)
            case .notYours: failure(403, "not_yours", exit: .refused)
            case .notClaude: failure(400, "not_claude", exit: .usage)
            case .running: failure(409, "running", exit: .failed)
            case .notResumable: failure(409, "not_resumable", exit: .failed)
            case .ownerStopped: failure(403, "owner_stopped", message: "the owner stopped it; only the owner resumes it", exit: .refused)
            }
        }
    }

    /// `resume`: the sessions `close` may end (`mayClose`: the ones it started, directly or
    /// through sessions it started), Claude sessions only, once stopped, with a conversation to
    /// resume. Itself is running by definition. A session of a shared project (`targetShared`)
    /// may be resumed by any session, but not when the owner stopped it (`stoppedBy == .owner`):
    /// that one only the owner resumes. Its own chain resumes it whoever stopped it, as before.
    public static func mayResume(caller: UUID, target: UUID, targetKind: SessionKind, running: Bool, resumable: Bool,
                                 startedBy: [UUID: UUID], openedBy: [UUID: UUID] = [:], settingOn: Bool,
                                 targetShared: Bool = false, stoppedBy: SessionStopper? = nil) -> ResumeCheck {
        guard settingOn else { return .settingOff }
        guard target != caller else { return .running }
        let own = mayClose(caller: caller, target: target, startedBy: startedBy, openedBy: openedBy)
        guard own || targetShared else { return .notYours }
        guard targetKind == .claude else { return .notClaude }
        guard !running else { return .running }
        if !own, stoppedBy == .owner { return .ownerStopped }
        return resumable ? .allowed : .notResumable
    }

    /// Whether a start (`new`, `resume`) goes now, waits in the start queue, or is refused.
    public enum Admission: Equatable, Sendable {
        case now
        /// Queued; the reason is what it waits for (`overloaded`, `busy`, `too_many_running`, `too_many_starts`).
        case queue(String)
        /// `429` with this code.
        case refuse(String)
    }

    /// The Mac's load first (`LoadThrottle.start`, `heldBy` names it), then the running cap and
    /// the caller's rate limit (`admitStart`'s refusal code, nil when it allowed it). `queue`:
    /// `--queue`, and always for automatic resumes.
    public static func admission(load: LoadThrottle.Start, heldBy: String, startRefusal: String?, queue: Bool) -> Admission {
        switch load {
        case .refuse: return .refuse(heldBy)
        case .queue: return .queue(heldBy)
        case .allow:
            guard let code = startRefusal else { return .now }
            return queue ? .queue(code) : .refuse(code)
        }
    }

    // MARK: Automatic resume

    public enum AutoResumeCheck: String, Equatable, Sendable {
        case resume
        /// Settings › Agents › the automatic resume is off.
        case off
        case notClaude = "not_claude"
        case running
        /// The owner stopped it (or it ended by itself): it stays stopped.
        case notAgentClosed = "not_agent_closed"
        /// Removed and no longer restorable, or no conversation to resume.
        case notResumable = "not_resumable"
    }

    /// A message (`send`) or the owner's answer (`decide`) for a stopped session: it's resumed
    /// only with the setting on, when it's a Claude session a session closed (never one the
    /// owner stopped), and its conversation can be resumed. Text the owner wrote to it (an inbox
    /// reply or message, `byOwner`) resumes it whoever stopped it: writing to it is asking it to go on.
    /// `stoppedOnLimit`: its conversation ends on a usage-limit hit nothing came after (it
    /// stopped on the limit, or the account move meant to carry it on failed): it was working,
    /// so a message resumes it whoever started it, unless the owner stopped it.
    public static func autoResume(enabled: Bool, kind: SessionKind, running: Bool, stoppedBy: SessionStopper?,
                                  resumable: Bool, shared: Bool = false, byOwner: Bool = false,
                                  stoppedOnLimit: Bool = false) -> AutoResumeCheck {
        guard enabled else { return .off }
        guard kind == .claude else { return .notClaude }
        guard !running else { return .running }
        // A shared project's standing agent that just ended (not the owner's Stop) is resumed too.
        guard byOwner || stoppedBy == .agent || (shared && stoppedBy == .exited)
                || (stoppedOnLimit && stoppedBy != .owner) else { return .notAgentClosed }
        return resumable ? .resume : .notResumable
    }

    /// Whether `send`'s caller may have its message resume `target`: the same chain as `resume`
    /// and its setting, and a token with the `start` scope (never a terminal a session opened).
    /// A shared project's session (`targetShared`) is open to any caller; `autoResume` still
    /// leaves the ones the owner stopped alone. So is the session that started the caller (a worker
    /// reporting to a lead that closed itself), while sessions may type into Claude
    /// (`mayTypeIntoClaude`): it could type the report if the lead were running. Only `send`, and
    /// only the direct starter: `resume`, `close` and the rest still go down the chain. Under the same
    /// setting a shared project's session (`callerShared`) reaches any session still in the list
    /// (`targetListed`): a gate's verdict for the lead that asked and closed itself meanwhile.
    /// A removed session is finished, so that doesn't bring it back.
    /// A session that stopped on the usage limit (`targetStoppedOnLimit`, still in the list) was
    /// working and would take the text typed if it ran: any caller reaches it under the same setting.
    public static func sendMayResume(caller: UUID, callerOpenedBy: UUID?, target: UUID, startedBy: [UUID: UUID],
                                     openedBy: [UUID: UUID] = [:], startSetting: Bool, targetShared: Bool = false,
                                     mayTypeIntoClaude: Bool = false, callerShared: Bool = false, targetListed: Bool = true,
                                     targetStoppedOnLimit: Bool = false) -> Bool {
        guard startSetting, scopes(openedBy: callerOpenedBy).contains(.start), target != caller else { return false }
        if mayTypeIntoClaude, startedBy[caller] == target || (callerShared && targetListed) { return true }
        if mayTypeIntoClaude, targetStoppedOnLimit, targetListed { return true }
        return targetShared || mayClose(caller: caller, target: target, startedBy: startedBy, openedBy: openedBy)
    }

    /// Text for `resume`'s answer.
    public static func resumedText(restored: Bool) -> String {
        restored ? "resumed (restored to the list)" : "resumed"
    }
}

/// `claudedeck resume`: `{"resumed":true,"id":…,"name":…,"restored":false}`.
public struct SessionCLIResumed: Encodable, Sendable, Equatable {
    public var resumed = true
    public var id: UUID
    public var name: String
    /// It had been removed from the list and was put back.
    public var restored: Bool

    public init(id: UUID, name: String, restored: Bool) {
        self.id = id
        self.name = name
        self.restored = restored
    }
}
