import AppKit
import ClaudeDeckCore
import Foundation
import Observation

/// What the sidebar shows for one ClaudeDeck session.
enum DisplayState: Equatable {
    case notStarted       // no terminal process (app just launched, or closed)
    case starting         // process running, no hook event yet
    case shell            // plain terminal (no Claude status)
    case activity(SessionActivity)
    case program(ProgramBadge) // plain terminal with Program Status on, and something to show

    var isBlocked: Bool {
        switch self {
        case .activity(let a): a.isBlocked
        case .program(let p): p.state == .blocked
        default: false
        }
    }
    var isRunning: Bool { self == .activity(.running) || program?.state == .working }
    /// "Your turn": Claude finished, or a terminal's command did (failed too).
    var isIdle: Bool { self == .activity(.idle) || program?.isOutcome == true }
    var program: ProgramBadge? { if case .program(let p) = self { p } else { nil } }
}

/// What a plain terminal's badge shows of its `ProgramStatus` (the message is the status detail).
struct ProgramBadge: Equatable {
    var state: ProgramStatus.State
    var exitCode: Int32?
    var kind: ProgramStatusReport.Kind?
    /// A service's listening ports.
    var ports: [Int]?

    init(_ status: ProgramStatus) {
        self.init(state: status.state, exitCode: status.exitCode, kind: status.kind, ports: status.ports)
    }

    init(state: ProgramStatus.State, exitCode: Int32? = nil, kind: ProgramStatusReport.Kind? = nil, ports: [Int]? = nil) {
        self.state = state
        self.exitCode = exitCode
        self.kind = kind
        self.ports = ports
    }

    var isOutcome: Bool { state == .finished || state == .failed }
}

struct SessionCounts: Equatable {
    var blocked = 0, running = 0, unseen = 0
}

struct SessionStatus: Equatable {
    var display: DisplayState
    var detail: String?
    var updatedAt: Date?
}

/// A state change worth telling the user about.
struct AttentionEvent {
    var sessionID: UUID
    var activity: SessionActivity
    var title: String
    var body: String
}

@MainActor
@Observable
final class AppModel {
    private(set) var deck: DeckData
    private(set) var hookStatuses: [UUID: HookStatus] = [:]
    private var transcriptSignals: [UUID: TranscriptSignal] = [:]
    /// Prompt queue: a queued message went in at this time; the next waits until Claude has
    /// taken it up (see `drainQueues`).
    @ObservationIgnored var queueAwaiting: [UUID: Date] = [:]
    /// Prompt queue: when a queued message last went in, and its text (the queue watchdog).
    @ObservationIgnored var queueDeliveredAt: [UUID: Date] = [:]
    @ObservationIgnored var queueLastTyped: [UUID: String] = [:]
    /// The queue head a "stuck" line was already logged for (one line per stuck message).
    @ObservationIgnored var queueStuckLogged: [UUID: UUID] = [:]
    @ObservationIgnored var queueWatchdogTask: Task<Void, Never>?
    /// Agents' notes by session (in memory; see AppModel+Agents).
    var agentNotes: [UUID: [AgentNote]] = [:]
    /// Prompts agents typed into sessions whose result goes back to them (AgentPromptDone).
    @ObservationIgnored var agentPromptWaits: [UUID: AgentPromptWait] = [:]
    /// Bumped on every change to a session's notes (remotes see it in the snapshot).
    @ObservationIgnored var agentNotesRevision: [UUID: Int] = [:]
    /// Agents' activity log (newest last).
    var agentActivity: [AgentActivity] = []
    /// The same log on disk (activity.log next to deck.json), kept across quits for diagnosis.
    @ObservationIgnored lazy var activityLogFile = ActivityLogFile(directory: ptyd.paths.directory)
    /// Notes that were sent on, queued or dismissed, by session (the review box), newest last.
    var agentReviewHistory: [UUID: [AgentReviewRecord]] = [:]
    /// The agents sheet on screen: what would be sent, or a session's past reviews.
    var agentSheet: AgentSheet?
    @ObservationIgnored var agentNotesSaveTask: Task<Void, Never>?
    /// Automatic agent requests: once per turn, a few rounds in a row (AgentTriggerGate).
    @ObservationIgnored var agentGate = AgentTriggerGate()
    /// Each Claude session's own token for `claudedeck-ask` (AgentAsk), made when it starts.
    @ObservationIgnored var askTokens: [UUID: String] = [:]
    @ObservationIgnored var askLimiter = AgentAskLimiter()
    /// `claudedeck` (AppModel+SessionCLI): each session's token and scopes, and what `wait` goes by.
    @ObservationIgnored var cli = SessionCLIBook()
    /// What `cli.known` last wrote to disk (only a change is written).
    @ObservationIgnored var savedCLITokens = SessionCLIKnownTokens()
    /// Drains `claudedeck new --queue` while anything waits (AppModel+SessionCLILaunch).
    @ObservationIgnored var cliQueueDrainer: Task<Void, Never>?
    /// `claudedeck sim`: the simulators sessions hold (AppModel+SessionCLISimulators).
    var simHolds = SimulatorHoldBook()
    /// One `sim acquire` at a time, so two sessions never pick the same device.
    @ObservationIgnored var simAcquireChain: Task<Void, Never>?
    /// The automatic pool prune: shortly after launch, then once a day.
    @ObservationIgnored var simPruneTask: Task<Void, Never>?
    /// Stall watch (AppModel+StallWatch): what is known per session, and the checking loop.
    @ObservationIgnored var stallTrackers: [UUID: StallTracker] = [:]
    @ObservationIgnored var stallTask: Task<Void, Never>?
    /// The command asked for a notification (AttentionCenter shows it).
    @ObservationIgnored var onSessionNotice: ((UUID, String) -> Void)?
    @ObservationIgnored var agentPromptSeen: [UUID: Date] = [:]
    @ObservationIgnored var agentTypedPrompts: [UUID: [String]] = [:]
    /// A note was added, answered or removed (remotes refresh the conversation).
    @ObservationIgnored var onAgentNotesChanged: (() -> Void)?
    /// Decisions sessions left for the owner (`claudedeck decide`; AppModel+Decisions.swift).
    var decisions = DecisionBook()
    /// A decision was added or answered (remotes get the snapshot, phones a push for a new one).
    @ObservationIgnored var onDecisionsChanged: ((_ added: OwnerDecision?) -> Void)?
    /// The Owner Inbox (`claudedeck inbox`, notify, ask; AppModel+Inbox.swift).
    var inbox = InboxBook()
    /// Set once each store is read from disk at launch. Before that nothing is saved: the
    /// inbox's view, shown before `start()`, once wrote its empty book over the real file.
    @ObservationIgnored var inboxLoaded = false
    @ObservationIgnored var decisionsLoaded = false
    @ObservationIgnored var portfolioLoaded = false
    /// A message was added (or anything changed: nil): notifications, the badge.
    @ObservationIgnored var onInboxChanged: ((_ added: InboxMessage?) -> Void)?
    /// The Portfolio: app cards and their waits (`claudedeck app`; AppModel+Portfolio.swift).
    var portfolio = PortfolioBook()
    /// A card or wait changed (remotes get the snapshot).
    @ObservationIgnored var onPortfolioChanged: (() -> Void)?
    /// The daily digest is out (AttentionCenter shows it): title, body.
    @ObservationIgnored var onPortfolioDigest: ((String, String) -> Void)?
    /// The minute tick the overdue badge reads (ages change with time, not data).
    var portfolioClock = Date()
    @ObservationIgnored var portfolioTask: Task<Void, Never>?
    let portfolioUI = PortfolioUIState()
    /// What the inbox views share (the draft, the reply being written, the main window's mode),
    /// so the main window's and the separate window's views are one inbox.
    let inboxUI = OwnerInboxUIState()
    /// Sessions that owe the inbox an answer: the message whose reply (or text) went in last.
    @ObservationIgnored var inboxAwaiting: [UUID: String] = [:]
    /// The last `Stop` looked at and the last turn read, per session.
    @ObservationIgnored var inboxStopSeen: [UUID: Date] = [:]
    @ObservationIgnored var inboxTurnsRead: [UUID: String] = [:]
    /// Approvals sessions wait on (ServerPlan gates, domain purchases; AppModel+Approvals.swift).
    let approvals = ApprovalQueue()
    /// The Duet connector (AppModel+Duet.swift).
    let duet = DuetController()
    /// The `claudedeck server` calls behind them and `approval wait`'s long polls.
    let approvalCalls = ApprovalCalls()
    /// An agent signed itself up through the local API and waits for approval (a notification).
    @ObservationIgnored var onAgentRegistered: ((AgentRegistration) -> Void)?
    /// Last time the user looked at a session while it was idle (clears the yellow "unseen" badge).
    /// Kept across launches: otherwise every finished session was "your turn" again in Waiting on
    /// You after each relaunch.
    private var seenAt: [UUID: Date] = AppModel.loadSeenAt() {
        didSet { AppModel.saveSeenAt(seenAt) }
    }
    private static let seenAtKey = "attention.seenAt"

    private static func loadSeenAt() -> [UUID: Date] {
        let raw = UserDefaults.windowState.dictionary(forKey: seenAtKey) as? [String: Double] ?? [:]
        var out: [UUID: Date] = [:]
        for (key, value) in raw { if let id = UUID(uuidString: key) { out[id] = Date(timeIntervalSince1970: value) } }
        return out
    }

    private static func saveSeenAt(_ seen: [UUID: Date]) {
        UserDefaults.windowState.set(Dictionary(uniqueKeysWithValues: seen.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }),
                                  forKey: seenAtKey)
    }
    var hookError: String?
    /// Project shown in the file browser: the last project or session clicked in the sidebar.
    var browsedProjectID: UUID?
    /// Session being dragged from the sidebar (set when the drag starts; the drop uses it directly
    /// instead of decoding the item provider).
    @ObservationIgnored var draggedSessionID: UUID?
    /// Projects and groups in the order they became active (sidebar "Active" section).
    @ObservationIgnored var activationOrder = ActivationOrder()
    /// Last time the user did something that may change the sidebar's rows (AppModel+Sidebar.swift).
    @ObservationIgnored var lastUserLayoutAction: Date = .distantPast
    /// Scrolls the sidebar to a session (⌘J, the waiting tray); the nonce repeats a reveal.
    var sidebarReveal: SidebarReveal?
    /// Last sidebar drag (not cleared by the drop) — tells a click from the start of a drag.
    @ObservationIgnored var lastDraggedSessionID: UUID?
    /// Highlighted sidebar row: a project or session id — whatever was clicked last.
    var sidebarSelection: UUID?
    /// Projects without a running session that the user opened in the sidebar (not persisted).
    var idleExpandedProjects: Set<UUID> = []
    var claudePath: String?
    /// Sessions being restarted (AppModel+Restart.swift): their brief exit isn't shown as "ended".
    var restartingSessions: Set<UUID> = []
    /// Sessions the owner just stopped (Stop): their exit keeps `stoppedBy = .owner`.
    @ObservationIgnored var ownerStops: Set<UUID> = []
    /// Who had stopped a session before its last launch: a start that ends within
    /// `failedStartWindow` (a dialog, a bad resume) keeps it instead of becoming `exited`.
    @ObservationIgnored var stopperAtLaunch: [UUID: SessionStopper] = [:]
    /// Which of Claude Code's account dialogs ClaudeDeck last answered, and when (AppModel+AccountDialog).
    @ObservationIgnored var accountDialogAnswered: [UUID: (kind: ClaudeAccountDialog.Kind, at: Date)] = [:]
    static let failedStartWindow: TimeInterval = 30
    /// How the last start of a Claude session was asked for, so a start that found no `claude`
    /// (the CLI updating itself) is repeated the same way (MissingClaudeRetry).
    @ObservationIgnored var lastLaunchRequest: [UUID: LaunchRequest] = [:]
    struct LaunchRequest {
        var resume: Bool, automatic: Bool, resumeID: String?, continueLatest: Bool
        /// It was to get the "continue" message (cut off mid-turn): the retry must too.
        var continues: Bool
    }
    /// Attempts used for a start that found no `claude`, and when the last one was scheduled
    /// (an old count no longer applies).
    @ObservationIgnored var missingClaudeAttempts: [UUID: (count: Int, at: Date)] = [:]

    @ObservationIgnored let terminals = TerminalRegistry()
    /// The session helper (Settings › Sessions › "Keep sessions running when ClaudeDeck quits").
    let ptyd = PtydController()
    @ObservationIgnored let store: DeckDataStore
    @ObservationIgnored private let statusDir = ProcessInfo.processInfo.environment["CLAUDEDECK_STATE_DIR"]
        .map { URL(fileURLWithPath: $0) } ?? StatusDirectory.defaultURL()
    /// Demo mode (tools/demo.sh): fixture data only — never touches ~/.claude/settings.json or iCloud.
    static let isDemo = ProcessInfo.processInfo.environment["CLAUDEDECK_DEMO"] != nil
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private(set) var tailers: [UUID: FileTailer] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Last notified state per session. Blocked states include the hook timestamp so a second
    /// permission request in the same turn notifies again.
    @ObservationIgnored private var lastNotified: [UUID: String] = [:]
    /// The same for plain terminals' program status ("state|since").
    @ObservationIgnored private var lastProgramNotified: [UUID: String] = [:]
    /// When the user last submitted input (Enter / a choice) while the session was blocked.
    private var answeredAt: [UUID: Date] = [:]
    /// After an automatic resume: `/compact`, then the "continue" message (afterResume). Read by
    /// the Remote Control off (AppModel+RemoteControl), which types only once these are done.
    @ObservationIgnored private(set) var pendingCompact: Set<UUID> = []
    /// Sessions with a `claudedeck compact` waiting for their turn to end (AppModel+SessionCLICompact).
    @ObservationIgnored var cliCompactsPending: Set<UUID> = []
    /// Of those, the ones still waiting for their turn or background tasks to end: messages go
    /// in meanwhile (a deferred compaction held AppFactory's messages for 10 minutes).
    @ObservationIgnored var cliCompactsWaiting: Set<UUID> = []
    /// Sessions a `claudedeck send` is checking its text in (AppModel+SendConfirm): not compacted meanwhile.
    @ObservationIgnored var sendsConfirming: Set<UUID> = []
    /// Live auto-compact (AppModel+LiveCompact): sessions that fired and wait for their context to
    /// drop below the threshold, the last turn end checked per session, and reads in flight.
    @ObservationIgnored var liveCompactDisarmed: Set<UUID> = []
    @ObservationIgnored var liveCompactCheckedAt: [UUID: Date] = [:]
    @ObservationIgnored var liveCompactReading: Set<UUID> = []
    /// Sessions `close` has typed `/exit` into and that haven't exited yet (a `send` meanwhile
    /// resumes them afterwards instead of typing onto the exit screen).
    @ObservationIgnored var cliExiting: Set<UUID> = []
    /// Automatically resumed sessions that get the "continue" message once resumed (and compacted).
    @ObservationIgnored private(set) var pendingContinue: Set<UUID> = []
    /// The Antigravity account's quota (`agy usage --json`), polled while agy is installed.
    let antigravityUsage = AntigravityUsageMonitor()
    /// The ChatGPT account's Codex quota (`codex app-server`), polled while Codex is on and installed.
    let codexUsage = CodexUsageMonitor()
    /// Coding agent CLIs found on this Mac (TerminalAgent.locate, refreshed off the main actor).
    var installedAgents: Set<TerminalAgent> = []
    /// `codex login status` ("Logged in using ChatGPT", "Not logged in"); nil until read.
    var codexAccountStatus: String?
    /// Agent terminals (TerminalAgent.swift): the first prompt, given to the agent at its next start.
    @ObservationIgnored var pendingAgentPrompts: [UUID: String] = [:]
    // MARK: Remote Control (AppModel+RemoteControl) — begin
    /// Running Claude sessions whose Claude Code Remote Control is on (its session registry).
    var remoteControlOn: Set<UUID> = []
    /// Sessions with a Remote Control off on its way (waiting for the turn, or typing).
    var remoteControlOffPending: Set<UUID> = []
    /// When ClaudeDeck resumed each session ("Keep Remote Control off" watches the next minute and a half).
    @ObservationIgnored var remoteControlResumedAt: [UUID: Date] = [:]
    @ObservationIgnored var remoteControlTask: Task<Void, Never>?
    /// Sessions whose `/compact` or continue message after a resume is still being typed (afterResume).
    @ObservationIgnored var resumeTyping: Set<UUID> = []
    // MARK: Remote Control — end
    /// Hook files older than the terminal's launch belong to a previous process.
    @ObservationIgnored private(set) var launchedAt: [UUID: Date] = [:]
    /// Claude sessions launched with the Pencil (Pen.app) MCP server (PaneHeader badge).
    private(set) var pencilSessions: Set<UUID> = []
    /// Set by the UI layer (notifications, dock, bounce).
    @ObservationIgnored var onAttention: ((AttentionEvent) -> Void)?
    @ObservationIgnored var onCountsChanged: (() -> Void)?
    /// A session's transcript grew (RemoteController tells phones with its conversation open).
    @ObservationIgnored var onTranscriptChanged: ((UUID) -> Void)?
    /// After the deck was saved (projects renamed, pinned…): remote mode republishes.
    @ObservationIgnored var onSaved: (() -> Void)?
    /// Opens the main window scene (set by a SwiftUI view that has `openWindow`).
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// Opens a file in the built-in editor window (set alongside `openMainWindow`).
    @ObservationIgnored var openEditorWindow: ((URL) -> Void)?
    /// Opens the Settings window (set alongside `openMainWindow`).
    @ObservationIgnored var openSettings: (() -> Void)?
    /// Opens the Owner Inbox's own window (set alongside `openMainWindow`).
    @ObservationIgnored var openInboxWindow: (() -> Void)?
    /// The main window's tabs (WorkspaceTabs.swift).
    let tabs = WorkspaceTabs()
    // MARK: iCloud sync (DeckSyncController) — begin
    @ObservationIgnored let sync = DeckSyncController()
    // MARK: iCloud sync — end
    /// Remote mode: host for other Macs / show another Mac's sessions (RemoteController).
    @ObservationIgnored let remote = RemoteController()
    /// The agents' local API (127.0.0.1; Settings → Agents).
    @ObservationIgnored let agentAPI = AgentAPIController()
    // MARK: Automations (AutomationScheduler) — begin
    @ObservationIgnored private(set) var automations: AutomationScheduler?
    @ObservationIgnored private(set) var githubEvents: GitHubEventPoller?
    // MARK: Automations — end
    // MARK: Usage meter (UsageMonitor, AppModel+UsageLimit) — begin
    let usage = UsageMonitor()
    /// Sessions that stopped on the plan's usage limit, waiting for the reset to be continued.
    var usageLimitHits: [UUID: UsageLimitHit] = [:]
    /// The reset each session was last continued for (one continue per limit event).
    @ObservationIgnored var continuedLimitResets: [UUID: Date] = [:]
    // MARK: Usage meter — end
    // MARK: Accounts (AppModel+Accounts) — begin
    /// Usage of each account besides the default one (`usage`), by account id.
    var accountUsage: [String: UsageMonitor] = [:]
    /// Accounts known to be used up (a session's limit message, a full window in the usage API):
    /// until when. Kept in `account-limits.json` across relaunches.
    var accountLimits: [String: AccountLimitRecord] = [:]
    /// Each session's last automatic move (`AccountPolicy.moveCooldown`).
    @ObservationIgnored var lastAccountMove: [UUID: Date] = [:]
    /// Sessions about to move before a message goes in (typed once they're back).
    var pendingAccountMoves: Set<UUID> = []
    /// Sessions that were moved while stopped on a limit and must get going again: the message
    /// they were sent, until their transcript shows it arrived (or a new limit).
    @ObservationIgnored var pendingKicks: [UUID: PendingKick] = [:]
    @ObservationIgnored var accountWatchTask: Task<Void, Never>?
    @ObservationIgnored var accountBalanceScheduled = false
    @ObservationIgnored var balancingAccounts = false
    /// Moved before a message went in: the first message typed after the move is watched like a
    /// continue (`pendingKicks`), since the fresh process may swallow it.
    @ObservationIgnored var deliveryMoved: Set<UUID> = []
    /// `hasBackgroundTasks`, by transcript size.
    @ObservationIgnored var backgroundTaskCheck: [UUID: (size: UInt64, running: Bool)] = [:]
    /// Sessions being moved to another account right now.
    var switchingAccounts: Set<UUID> = []
    /// Who is logged in on each account (from its `.claude.json`), refreshed with the usage.
    var accountLogins: [String: String] = [:]
    /// The Claude account (accountUuid) behind each login, the default one included
    /// (refreshAccountLogins): logins sharing one share its limits.
    var accountIdentities: [String: String] = [:]
    /// The limit hit each session was last offered a switch for (notify mode: one offer per hit).
    @ObservationIgnored var accountSwitchOffered: [UUID: Date] = [:]
    /// A notification's "Switch account" action, posted by AttentionCenter.
    @ObservationIgnored var onAccountNotice: ((AccountNotice) -> Void)?
    // MARK: Accounts — end

    init(store: DeckDataStore = .default()) {
        self.store = store
        self.deck = store.load()
        terminals.onExit = { [weak self] id, status in
            guard let self else { return }
            if let status { cli.processExits[id] = SessionCLI.exitCode(waitStatus: status) }
            let ranFor = launchedAt[id].map { Date().timeIntervalSince($0) } ?? .infinity
            terminalExited(id)
            if let status, MissingClaudeRetry.isCommandNotFound(waitStatus: status) { retryMissingClaude(id, ranFor: ranFor) }
        }
        terminals.onProgramStatus = { [weak self] id in self?.programStatusChanged(id) }
        terminals.serviceOverride = { [weak self] id in self?.deck.session(id)?.serviceOverride }
        terminals.shellIntegrationFolder = store.url.deletingLastPathComponent().appending(path: "ShellIntegration")
        terminals.onUserInput = { [weak self] id, data in self?.userTyped(id, data) }
        terminals.fontSize = deck.settings.terminalFontSize
        terminals.onZoom = { [weak self] step in self?.zoomTerminals(by: Double(step)) }
        terminals.onOpenFile = { [weak self] url in
            guard let self else { return }
            self.openMainWindow?()
            EditorOpener.openDefault(url, model: self)
        }
        terminals.onOwnerLink = { [weak self] link in self?.open(link) }
        terminals.transcriptPath = { [weak self] id in self?.deck.transcriptPath(for: id) }
        terminals.onHelperStarted = { [weak self] id, info, instance in self?.helperSessionStarted(id, info, instance: instance) }
        // Clicking into a pane's terminal focuses that session.
        terminals.onFocus = { [weak self] id in
            guard let self, self.deck.selectedSessionID != id else { return }
            self.selectedSessionID = id
        }
    }

    // MARK: Lifecycle

    func start() {
        loadCLITokens() // before anything reattaches a session or answers a request
        ptyd.model = self
        if !Self.isDemo { installHooks() }
        startResourcesDropWatch()
        automations = AutomationScheduler(model: self) // marks runs interrupted by the last quit
        githubEvents = automations.map { GitHubEventPoller(model: self, scheduler: $0) }
        watcher = DirectoryWatcher(url: statusDir) { [weak self] in
            Task { @MainActor in self?.reloadStatuses() }
        }
        watcher?.start()
        reloadStatuses(initial: true)
        cleanupStatusFiles()
        if !Self.isDemo { sync.start(model: self) } // iCloud sync (no-op unless enabled)
        remote.start(model: self) // no-op unless remote mode is on in Settings
        agentAPI.start(model: self) // no-op unless the agents' API is on
        installAskScript()
        installCLIScript() // only while the command-line tool is on
        loadSimulatorHolds()
        duet.model = self
        duet.load()
        startSimulatorPoolPruning() // after the holds of gone sessions are dropped
        DiskController.shared.start(model: self) // project sizes and finished worktrees
        LoadController.shared.start(model: self) // the Mac's load, every 12 s off the main thread
        startStallWatch() // only checks while the setting is on
        startQueueWatchdog()
        startRemoteControlWatch() // reads Claude Code's session registry every few seconds
        loadAgentNotes()
        loadDecisions()
        loadInbox()
        loadPortfolio() // after decisions and the inbox: waits close on their refs
        loadApprovals()
        loadAccountLimits()
        usage.onUpdate = { [weak self] in self?.accountUsageUpdated(ClaudeAccounts.defaultID) }
        usage.start()
        refreshAgentInstalls() // starts the quota pollers of the agents that are on
        syncAccountMonitors() // nothing without other accounts
        startAccountWatch() // limits, continues and moves between accounts (AppModel+UsageLimit)
        trackMenuBarCounts()
        menuBarCountsObserver = NotificationCenter.default.addObserver(forName: AppVisibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishMenuBarCounts() }
        }
        // Resolving `claude` runs the login shell; keep it off the main thread.
        Task { @MainActor in
            // Sessions still running in the session helper come back first (attached, with their
            // scrollback); nothing that may still run there is started before this answer.
            await ptyd.prepare(enabled: deck.settings.keepSessionsRunning,
                               needed: deck.sessions.contains { $0.helperHost != nil })
            attachHelperSessions()
            claudePath = await Task.detached { ShellEnvironment.resolveClaude() }.value
            // If an update is waiting, ask about it first: installing relaunches the app, and the
            // sessions would otherwise start twice.
            launchDeferred = true
            AppUpdater.shared.startHoldingForUpdate(model: self) { [weak self] in
                guard let self else { return }
                self.launchDeferred = false
                self.launchInitialSessions()
                // `claudedeck new --queue` left from the last run: after the sessions it would
                // count against the running cap are back.
                self.resumeCLIQueue()
                if !Self.isDemo { self.startSimulatorIdleWatch() }
                if !Self.isDemo { self.automations?.start() } // 30 s schedule check + on wake
                if !Self.isDemo { self.githubEvents?.start() } // GitHub trigger poll every 2 min
            }
        }
    }

    private func launchInitialSessions() {
        let toStart = deck.sessionsToStartOnLaunch(resumeOpen: deck.settings.resumeOnLaunch)
        for session in deck.sessions where session.isOpen && !toStart.contains(where: { $0.id == session.id })
            && !terminals.isRunning(session.id) && ptyd.held[session.id] == nil {
            deck.updateSession(session.id) { $0.isOpen = false }
        }
        for session in toStart where !terminals.isRunning(session.id) && ptyd.held[session.id] == nil {
            launch(session.id, resume: true, automatic: true)
        }
        // The selected session comes up so the window isn't empty, but it wasn't open (ended, or
        // resume on launch is off): nothing is typed into it (no continue message, no /compact).
        if let selected = deck.selectedSessionID, deck.session(selected) != nil, !terminals.isRunning(selected) {
            launch(selected, resume: true, automatic: false)
        }
        scheduleSave()
    }

    /// Set by `prepareForQuit`: the exits and hook events that follow must not overwrite what it saved.
    @ObservationIgnored private var isQuitting = false
    /// True while the launch update check holds the sessions back; quitting then (to install the
    /// update) must keep them marked open.
    @ObservationIgnored private var launchDeferred = false

    /// Called on quit: remember which sessions were open so they come back next launch.
    func prepareForQuit() {
        isQuitting = true
        // A terminal with a command whose "start automatically" is off doesn't stay in the session
        // helper: it would come back running at launch, which is what that switch says not to do.
        // Not when relaunching into an update: that isn't the owner closing ClaudeDeck.
        for session in deck.sessions where !AppUpdater.shared.relaunchingForUpdate
            && session.kind == .shell && session.startupCommand != nil && !session.autoStart
            && terminals.isInHelper(session.id) {
            terminals.terminate(session.id)
        }
        for session in deck.sessions {
            let open = terminals.isRunning(session.id)
            if launchDeferred, !open { continue } // not started yet: keep what the last quit saved
            let display = status(of: session.id).display
            // Only work in progress: a session waiting on the user (idle, a question, a
            // permission) stays as it was, so the continue message can't decide for them.
            let busy = open && session.kind == .claude && display.isRunning
            deck.updateSession(session.id) {
                $0.isOpen = open
                $0.busyAtQuit = busy
            }
        }
        saveNow()
        remote.stop()
        terminals.terminateAll()
        ptyd.detachForQuit()
    }

    func installHooks() {
        do {
            try HookInstaller.default().install()
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
    }

    func uninstallHooks() {
        do {
            try HookInstaller.default().uninstall()
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
    }

    /// An agent terminal (agy) runs in the foreground all the time and reports only while it works
    /// or waits on a prompt: no report, or a finished one, is its turn ended, shown like Claude's
    /// "Your turn" rather than a bare "Terminal". Its title is the launch command line, not news.
    private func agentStatus(of id: UUID, agent: TerminalAgent) -> SessionStatus {
        let title = terminals.titles[id].flatMap { title in
            title.hasPrefix(agent.executable) || title.hasPrefix(agent.cliName) ? nil : title
        }
        let raw = terminals.programStatuses[id]
        switch raw?.state {
        case .working?, .blocked?, .failed?:
            let program = raw!
            return SessionStatus(display: .program(ProgramBadge(program)), detail: program.message ?? title, updatedAt: program.since)
        case .finished?, .service?, nil:
            let since = raw?.since ?? terminals.programIdleSince[id] ?? launchedAt[id]
            return SessionStatus(display: .activity(.idle), detail: raw?.message ?? title, updatedAt: since)
        }
    }

    func canResume(_ id: UUID) -> Bool { deck.resumableID(for: id) != nil }

    var hooksInstalled: Bool { HookInstaller.default().isInstalled() }

    // MARK: Status

    func status(of id: UUID) -> SessionStatus {
        if deck.session(id)?.kind == .shell {
            guard terminals.isRunning(id) else { return SessionStatus(display: .notStarted, detail: nil, updatedAt: nil) }
            if let agent = deck.session(id)?.terminalAgent { return agentStatus(of: id, agent: agent) }
            if let raw = terminals.programStatuses[id], deck.showsProgramStatus(id) {
                // A service marked by hand, or one marked "not a service" (TerminalService.swift).
                let program = TerminalService.applying(override: deck.session(id)?.serviceOverride, to: raw)
                return SessionStatus(display: .program(ProgramBadge(program)), detail: program.message ?? terminals.titles[id],
                                     updatedAt: program.since)
            }
            return SessionStatus(display: .shell, detail: terminals.titles[id], updatedAt: nil)
        }
        guard terminals.isRunning(id) else {
            return SessionStatus(display: .notStarted, detail: nil, updatedAt: deck.session(id)?.lastActivityAt)
        }
        guard let resolved = EffectiveStatus.resolve(
            hook: hookStatuses[id], transcript: transcriptSignals[id], answeredAt: answeredAt[id], processAlive: true
        ) else {
            return SessionStatus(display: .starting, detail: nil, updatedAt: nil)
        }
        return SessionStatus(display: .activity(resolved.activity), detail: resolved.detail, updatedAt: resolved.updatedAt)
    }

    /// When the running process of a session started (nil while it isn't running). Not observed
    /// on its own: it changes with `terminals.isRunning`, which is.
    func runningSince(_ id: UUID) -> Date? {
        terminals.isRunning(id) ? launchedAt[id] : nil
    }

    /// Idle and not yet looked at since it became idle.
    func isUnseenIdle(_ id: UUID) -> Bool {
        let s = status(of: id)
        guard s.display.isIdle, let at = s.updatedAt else { return false }
        if hookStatuses[id]?.event == "SessionStart" { return false }
        if turnGoesToStarter(id) { return false }
        return at > (seenAt[id] ?? .distantPast)
    }

    /// A session another session started, whose starter is still there to pick up its turn.
    func turnGoesToStarter(_ id: UUID) -> Bool {
        guard deck.settings.startedSessionsTurnGoesToStarter, let starter = deck.session(id)?.startedBy else { return false }
        return deck.session(starter) != nil
    }

    func needsAttention(_ id: UUID) -> Bool { status(of: id).display.isBlocked || isUnseenIdle(id) }

    var counts: SessionCounts {
        var c = SessionCounts()
        for s in deck.sessions {
            let st = status(of: s.id)
            if st.display.isBlocked { c.blocked += 1 }
            else if st.display.isRunning { c.running += 1 }
            else if isUnseenIdle(s.id) { c.unseen += 1 }
        }
        return c
    }

    /// `counts` for the menu bar label. A status item redraw snapshots the whole label, and
    /// `counts` reads nearly all session state: the label reads this copy instead, written only
    /// when a number changes and while the screen can be seen (caught up when it can again).
    private(set) var menuBarCounts = SessionCounts()
    @ObservationIgnored private var latestCounts = SessionCounts()
    @ObservationIgnored private var menuBarCountsObserver: Any?

    /// Recomputes `counts` after every change to what it reads (call once: each run re-arms itself).
    private func trackMenuBarCounts() {
        latestCounts = withObservationTracking { counts } onChange: { [weak self] in
            Task { @MainActor in self?.trackMenuBarCounts() }
        }
        publishMenuBarCounts()
    }

    private func publishMenuBarCounts() {
        if AppVisibility.shared.screenVisible, latestCounts != menuBarCounts { menuBarCounts = latestCounts }
    }

    /// Sessions waiting for the user: blocked first, then finished-but-unseen; newest first.
    var attentionSessions: [DeckSession] {
        deck.sessions
            .filter { needsAttention($0.id) }
            .sorted {
                let (a, b) = (status(of: $0.id), status(of: $1.id))
                if a.display.isBlocked != b.display.isBlocked { return a.display.isBlocked }
                return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
            }
    }

    func markSeen(_ id: UUID) {
        seenAt[id] = Date()
        onCountsChanged?()
    }

    private func reloadStatuses(initial: Bool = false) {
        let entries = StatusDirectory.readAll(in: statusDir)
        let latest = StatusDirectory.latestByTerminal(entries.map(\.status))
        var next: [UUID: HookStatus] = [:]
        for session in deck.sessions {
            guard let status = latest[session.id.uuidString] else { continue }
            if let launched = launchedAt[session.id], status.updatedAt < launched { continue }
            next[session.id] = status
        }
        let previous = hookStatuses
        if next != previous { hookStatuses = next }

        for (id, status) in next where previous[id] != status {
            stallProgress(id, at: status.updatedAt)
            if deck.session(id)?.claudeSessionID != status.sessionID || deck.session(id)?.lastActivityAt != status.updatedAt {
                deck.updateSession(id) {
                    $0.claudeSessionID = status.sessionID
                    $0.transcriptPath = status.transcriptPath
                    $0.lastActivityAt = status.updatedAt
                    // The worktree Claude created; only SessionStart, cwd may drift later.
                    if $0.worktreeName != nil, let cwd = status.cwd, status.event == "SessionStart" || $0.workingDirectory == nil {
                        $0.workingDirectory = cwd
                    }
                }
                scheduleSave()
            }
            followTranscript(for: id, path: status.transcriptPath)
            if status.event == "SessionStart", status.source == "resume" { afterResume(id, transcript: status.transcriptPath) }
            // A turn just ended: is the context over the live auto-compact threshold?
            if !initial, status.event == "Stop", status.state == .idle { checkLiveCompact(id, hook: status) }
        }
        trackInterruptibleWork()
        if initial {
            for id in next.keys { lastNotified[id] = notifyKey(id) }
        } else {
            emitAttentionChanges()
        }
        onCountsChanged?()
        drainQueues()
        triggerAgents()
        checkAgentPromptWaits()
        watchInboxTurns(initial: initial)
    }

    /// Keeps `busyAtQuit` current for running Claude sessions, so a session that was working when
    /// the app crashed or was force-quit also continues on the next launch (a normal quit sets it
    /// in `prepareForQuit`).
    private func trackInterruptibleWork() {
        guard !isQuitting else { return }
        var changed = false
        for session in deck.sessions where session.kind == .claude && terminals.isRunning(session.id) {
            let display = status(of: session.id).display
            let busy = display.isRunning
            if session.busyAtQuit != busy {
                deck.updateSession(session.id) { $0.busyAtQuit = busy }
                changed = true
            }
        }
        if changed { scheduleSave() }
    }

    private func followTranscript(for id: UUID, path: String?) {
        guard let path else { return }
        if tailers[id]?.url.path == path { return }
        tailers[id]?.stop()
        tailers[id] = nil
        let tailer = FileTailer(url: URL(fileURLWithPath: path)) { [weak self] chunk in
            MainActor.assumeIsolated {
                self?.onTranscriptChanged?(id)
                self?.stallTranscriptGrew(id, chunk: chunk)
                self?.kickTranscriptGrew(id, chunk: chunk)
            }
            // Only look for limit events when the chunk may hold one or a hit is waiting to be cleared.
            let mayMatter = chunk.contains(#""rate_limit""#) || chunk.contains(#""isApiErrorMessage":true"#)
                || MainActor.assumeIsolated { self?.usageLimitHits[id] != nil }
            if mayMatter, let limit = Transcript.lastUsageLimitEvent(in: chunk) {
                Task { @MainActor in self?.receiveUsageLimit(limit, for: id) }
            }
            guard let signal = Transcript.lastSignal(in: chunk) else { return }
            Task { @MainActor in self?.receive(signal, for: id) }
        }
        // The transcript appears with the first message; retried on the next status update.
        if tailer.start() {
            tailers[id] = tailer
            // The tailer starts at the end: a limit this process stopped on before ClaudeDeck
            // (re)attached would go unseen (AppModel+UsageLimit).
            rescanUsageLimit(id, path: path)
        }
    }

    private func receive(_ signal: TranscriptSignal, for id: UUID) {
        transcriptSignals[id] = signal
        emitAttentionChanges()
        onCountsChanged?()
        drainQueues()
        triggerAgents()
        checkAgentPromptWaits()
    }

    private func notifyKey(_ id: UUID) -> String? {
        guard let activity = status(of: id).display.activityValue else { return nil }
        if activity.isBlocked, let at = hookStatuses[id]?.updatedAt { return "\(activity)|\(at.timeIntervalSince1970)" }
        return activity.rawValue
    }

    /// Idle because of an interrupt or denial recorded in the transcript (not a Stop hook).
    private func endedByUser(_ id: UUID) -> Bool {
        guard let signal = transcriptSignals[id], let hook = hookStatuses[id] else { return false }
        return signal.at > hook.updatedAt && hook.state != .idle
    }

    /// Enter or a numbered choice while blocked = the user answered the prompt.
    private func userTyped(_ id: UUID, _ data: ArraySlice<UInt8>) {
        guard status(of: id).display.isBlocked else { return }
        let answered = data.contains(13) || (data.count == 1 && (0x31...0x39).contains(data.first!))
        guard answered else { return }
        answeredAt[id] = Date()
        lastNotified[id] = notifyKey(id)
        onCountsChanged?()
    }

    private func emitAttentionChanges() {
        for session in deck.sessions {
            let status = status(of: session.id)
            let key = notifyKey(session.id)
            defer { lastNotified[session.id] = key }
            guard let activity = status.display.activityValue, key != lastNotified[session.id], activity.isAttention else { continue }
            // Finished while the user is looking at it: already seen.
            if activity == .idle, isVisible(session.id) { seenAt[session.id] = Date() }
            // Esc / denied permission: the user did it themselves — no notification, not "unseen".
            if activity == .idle, endedByUser(session.id) {
                seenAt[session.id] = Date()
                continue
            }
            // Startup / resume sessions land in idle — that's not news.
            if activity == .idle, hookStatuses[session.id]?.event == "SessionStart" { continue }
            // Its starter waits on it: the turn is the starter's, already "read" for the user.
            if activity == .idle, turnGoesToStarter(session.id) {
                seenAt[session.id] = Date()
                continue
            }
            let project = deck.project(session.projectID)?.name ?? ""
            let title = session.name == project || project.isEmpty ? session.name : "\(session.name) — \(project)"
            let body: String = switch activity {
            case .needsPermission: String(localized: "Needs permission") + (status.detail.map { ": \($0)" } ?? "")
            case .needsAnswer: String(localized: "Asking a question") + (status.detail.map { ": \($0)" } ?? "")
            case .idle: status.detail.map { String(localized: "Done — \($0)") } ?? String(localized: "Done — your turn")
            default: ""
            }
            onAttention?(AttentionEvent(sessionID: session.id, activity: activity, title: title, body: body))
        }
    }

    // MARK: Program status (plain terminals)

    /// A plain terminal's program status changed: tell the user when it needs them (blocked) or
    /// has a result (finished, failed), like a Claude session; update the badge and remotes.
    private func programStatusChanged(_ id: UUID) {
        defer { onCountsChanged?() }
        // An agent terminal (agy) that stops reporting has ended its turn: news, like Claude's.
        if let session = deck.session(id), session.terminalAgent != nil, terminals.programStatuses[id] == nil,
           terminals.isRunning(id), let since = terminals.programIdleSince[id] {
            let key = "idle|\(since.timeIntervalSince1970)"
            guard lastProgramNotified[id] != key else { return }
            lastProgramNotified[id] = key
            if isVisible(id) { seenAt[id] = Date() }
            // A short quiet gap between two steps is not the end of its turn.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.terminals.programStatuses[id] == nil, self.terminals.programIdleSince[id] == since,
                      self.terminals.isRunning(id) else { return }
                let project = self.deck.project(session.projectID)?.name ?? ""
                let title = session.name == project || project.isEmpty ? session.name : "\(session.name) — \(project)"
                self.onAttention?(AttentionEvent(sessionID: id, activity: .idle, title: title,
                                                 body: StatusStyle.label(for: .activity(.idle))))
            }
            return
        }
        // Working and serving are no news; a service that exits is (finished or failed).
        guard let session = deck.session(id), let program = terminals.programStatuses[id], deck.showsProgramStatus(id),
              program.state != .working, program.state != .service else { return }
        let key = "\(program.state.rawValue)|\(program.since.timeIntervalSince1970)"
        guard lastProgramNotified[id] != key else { return }
        lastProgramNotified[id] = key
        // Finished while the user is looking at it: already seen.
        if program.isOutcome, isVisible(id) { seenAt[id] = Date() }
        let project = deck.project(session.projectID)?.name ?? ""
        let title = session.name == project || project.isEmpty ? session.name : "\(session.name) — \(project)"
        let body = StatusStyle.label(for: .program(ProgramBadge(program))) + (program.message.map { ": \($0)" } ?? "")
        onAttention?(AttentionEvent(sessionID: id, activity: program.state == .blocked ? .needsAnswer : .idle, title: title, body: body))
    }

    /// Turns Program Status on or off for one terminal (nil: follow the default in Settings).
    func setShowProgramStatus(_ on: Bool?, for id: UUID) {
        mutate { $0.updateSession(id) { $0.showProgramStatus = on } }
        applyProgramStatusSettings()
    }

    /// Marks a terminal as a service (dev server, watcher) or not; nil: decided by its ports.
    func setServiceOverride(_ value: Bool?, for id: UUID) {
        mutate { $0.updateSession(id) { $0.serviceOverride = value } }
        onCountsChanged?()
    }

    /// Settings › Terminals: the default for terminals that haven't been set on their own.
    func setTerminalProgramStatusDefault(_ on: Bool) {
        mutate { $0.settings.terminalProgramStatus = on }
        applyProgramStatusSettings()
    }

    /// Running terminals follow a changed setting at once (OSC 7501); the shell integration's
    /// command marks come with the terminal's next start.
    private func applyProgramStatusSettings() {
        for session in deck.sessions where session.kind == .shell && terminals.isRunning(session.id) {
            terminals.showProgramStatus(deck.showsProgramStatus(session.id), for: session.id)
        }
        onCountsChanged?()
    }

    private func cleanupStatusFiles() {
        let entries = StatusDirectory.readAll(in: statusDir)
        for url in StatusDirectory.filesToDelete(entries, now: Date()) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Terminals

    func launch(_ id: UUID, resume: Bool, automatic: Bool = false, resumeID: String? = nil, continueLatest: Bool = false) {
        guard let session = deck.session(id), let project = deck.project(session.projectID) else { return }
        if terminals.isRunning(id) { return }
        // The one place every start goes through: a session that may still run in the session
        // helper is attached (or left alone), never started a second time.
        guard ptyd.prepared else {
            ptyd.whenPrepared { [weak self] in
                self?.launch(id, resume: resume, automatic: automatic, resumeID: resumeID, continueLatest: continueLatest)
            }
            return
        }
        switch ptyd.gate(for: session) {
        case .attach(let info):
            attachFromHelper(id, info, readOnly: false)
            return
        case .attachReadOnly(let info):
            attachFromHelper(id, info, readOnly: true)
            return
        case .hold(let reason):
            ptyd.held[id] = reason
            return
        case .ended, .proceed:
            ptyd.held[id] = nil
            if session.helperHost != nil { deck.updateSession(id) { $0.helperHost = nil } }
        }
        if session.kind == .shell, let target = session.serverPlanTerminal {
            // Always local: its process is ClaudeDeck itself bridging the pty to the panel.
            launchServerPlanTerminal(id, target: target, cwd: project.path)
            return
        }
        // Terminals `claudedeck open` started stay local too: `wait` and `send` read their pty
        // (foreground job, line editing), which a session in the helper doesn't expose.
        let helper = session.openedBy == nil ? ptyd.clientForNewSessions(enabled: deck.settings.keepSessionsRunning) : nil
        let cliEnv = cliEnvironment(for: id)
        if session.kind == .shell {
            // A terminal `claudedeck open` started elsewhere keeps its folder.
            let folder = session.workingDirectory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            cli.restarted(id)
            // A terminal given an account (the login terminal Settings › Accounts opens) runs `claude` on it.
            let accountEnv = ClaudeAccounts.environment(for: deck.settings.account(session.account))
            let agentEnv = session.terminalAgent?.environment ?? [:]
            terminals.startShell(id: id, cwd: folder ?? project.path, programStatus: deck.showsProgramStatus(id),
                                 environment: cliEnv.merging(accountEnv) { $1 }.merging(agentEnv) { $1 },
                                 helper: helper, helperMeta: ["cliToken": cliEnv[SessionCLI.Env.token] ?? ""])
            let typed = session.terminalAgent.map { agentCommand(for: session, agent: $0, resume: resume, cwd: folder ?? project.path) }
                ?? session.startupCommand
            if session.terminalAgent != nil { launchedAt[id] = Date() }
            terminals.titleStatusAgents[id] = session.terminalAgent.flatMap { $0.statusFromTitle ? $0 : nil }
            if let command = typed?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
                // Typed like the user would once the shell had a moment to load its rc files
                // (the pty buffers it meanwhile), so it lands in history and Ctrl+C keeps the shell.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    terminals.type(command + "\r", into: id)
                }
            }
            deck.updateSession(id) { $0.isOpen = true }
            scheduleSave()
            onCountsChanged?()
            return
        }
        let sid = resumeID ?? (resume ? deck.resumableID(for: id) : nil)
        var args = ["--name", session.name]
        if let sid { args += ["--resume", sid] } else if continueLatest { args.append("--continue") }
        // Worktree sessions run in their worktree; `--worktree` only when it doesn't exist yet.
        let worktreeDir = session.workingDirectory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        if sid == nil, worktreeDir == nil, let worktree = session.worktreeName { args += ["--worktree", worktree] }
        if automatic, sid != nil, deck.settings.compactOnResume { pendingCompact.insert(id) }
        // `--resume` turns Remote Control back on if the conversation had it (RemoteControl.swift).
        if sid != nil, deck.settings.keepRemoteControlOff { remoteControlResumedAt[id] = Date() } else { remoteControlResumedAt[id] = nil }
        // A session cut off mid-turn picks up where it left off; one whose turn it was (idle, or a
        // question or permission on screen) waits for the user, unless Settings says every session.
        if sid != nil, session.busyAtQuit || (automatic && deck.settings.continueAllOnResume) {
            pendingContinue.insert(id)
        }
        stopperAtLaunch[id] = session.stoppedBy
        lastLaunchRequest[id] = LaunchRequest(resume: resume, automatic: automatic, resumeID: resumeID,
                                              continueLatest: continueLatest, continues: pendingContinue.contains(id))
        deck.updateSession(id) { $0.busyAtQuit = false; $0.stoppedBy = nil }
        transcriptSignals[id] = nil
        usageLimitHits[id] = nil
        answeredAt[id] = nil
        hookStatuses[id] = nil
        launchedAt[id] = Date()
        // Pencil MCP first: `--mcp-config` is variadic and the following `--name` ends it.
        let pencil = PencilApp.launchArgs(enabled: deck.settings.pencilMCP)
        let ask = askEnvironment(for: id)
        // `claudedeck new` options (mode, allowed tools, model, effort); `--allowedTools` is
        // variadic too, and `--name` ends it.
        let options = cliLaunchArguments(for: session)
        // The Claude account (AppModel+Accounts): nothing for the default one.
        let accountEnv = accountEnvironment(forLaunch: id, fresh: sid == nil && !continueLatest, cwd: worktreeDir ?? project.path)
        // The project's `preset set --mcp-only` (AppModel+MCPAllowList): only those MCP servers.
        let mcp = mcpLaunch(for: session, pencil: pencil, cwd: worktreeDir ?? project.path, accountEnv: accountEnv)
        if mcp.pencil { pencilSessions.insert(id) } else { pencilSessions.remove(id) }
        if sid != nil, let launched = launchedAt[id] { watchAccountDialog(id, launched: launched) }
        terminals.start(id: id, cwd: worktreeDir ?? project.path, claudePath: claudePath, args: mcp.args + options + args,
                        environment: ask.merging(cliEnv) { $1 }.merging(accountEnv) { $1 }.merging(mcp.environment) { $1 }, helper: helper,
                        helperMeta: ["askToken": ask["CLAUDEDECK_ASK_TOKEN"] ?? "", "pencil": mcp.pencil ? "1" : "0",
                                     "cliToken": cliEnv[SessionCLI.Env.token] ?? ""])
        deck.updateSession(id) { $0.isOpen = true }
        lastNotified[id] = nil
        scheduleSave()
        onCountsChanged?()
    }

    /// Shows a session whose process runs in the session helper: no new process, no resume, no
    /// "continue" message. Its hook files since the process started still count.
    func attachFromHelper(_ id: UUID, _ info: PtydSessionInfo, readOnly: Bool) {
        guard let session = deck.session(id), let project = deck.project(session.projectID),
              let client = ptyd.client, !terminals.isRunning(id) else { return }
        ptyd.held[id] = nil
        launchedAt[id] = Date(timeIntervalSince1970: info.startedAt - 1)
        if let token = info.meta["askToken"] { askTokens[id] = token }
        if info.meta["pencil"] == "1" { pencilSessions.insert(id) } else { pencilSessions.remove(id) }
        // The claudedeck token it was started with (the process still has it in its environment).
        if let token = info.meta["cliToken"], !token.isEmpty, deck.settings.sessionCLIEnabled {
            cli.adopt(token, for: id, scopes: SessionCLI.scopes(openedBy: session.openedBy, kind: session.kind, agent: session.terminalAgent != nil))
            saveCLITokens()
        }
        terminals.attachHelper(id, cwd: session.workingDirectory ?? project.path, isClaude: session.kind == .claude,
                               client: client, readOnly: readOnly, known: info)
        // Program Status: the replayed scrollback brings back its last report (DeckTerminalView.replay).
        if session.kind == .shell, deck.showsProgramStatus(id) { terminals.showProgramStatus(true, for: id) }
        deck.updateSession(id) { $0.isOpen = true }
        lastNotified[id] = nil
        reloadStatuses(initial: true)
        scheduleSave()
        onCountsChanged?()
    }

    /// After an automatic resume: `/compact` if the context is over the threshold, then the
    /// "continue" message (after compaction has finished) — each only if enabled for this session.
    private func afterResume(_ id: UUID, transcript: String?) {
        let wantsCompact = pendingCompact.remove(id) != nil
        let wantsContinue = pendingContinue.remove(id) != nil
        guard wantsCompact || wantsContinue else { return }
        let threshold = deck.settings.compactThresholdTokens
        // Until the last of it is typed, nothing else types into it (the Remote Control off).
        resumeTyping.insert(id)
        Task { @MainActor in
            defer { resumeTyping.remove(id) }
            // Give the TUI a moment to draw its prompt; then type like the user would.
            try? await Task.sleep(for: .seconds(2))
            // Claude Code's "belongs to another account" dialog first (its Return would pick Exit).
            for _ in 0..<5 where resolveAccountDialog(id) { try? await Task.sleep(for: .seconds(3)) }
            if wantsCompact, let transcript {
                // The real context size (not the transcript file size, which never shrinks).
                let url = URL(fileURLWithPath: transcript)
                let tokens = await Task.detached { Transcript.contextTokens(of: url) }.value ?? 0
                if tokens > threshold {
                    let sentAt = Date()
                    terminals.type("/compact\r", into: id)
                    await waitUntilIdle(id, after: sentAt, timeout: .seconds(600))
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            guard wantsContinue else { return }
            await sendContinueMessage(id)
        }
    }

    /// Types the "continue" message (Settings › Sessions) into a running Claude session.
    func sendContinueMessage(_ id: UUID, message given: String? = nil) async {
        guard terminals.isRunning(id) else { return }
        // Wait for this process's SessionStart: typed earlier, the text can land before the input exists.
        let launched = launchedAt[id] ?? .distantPast
        let readyBy = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < readyBy, terminals.isRunning(id),
              !(hookStatuses[id].map { $0.updatedAt >= launched } ?? false) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Claude Code's "belongs to another account" dialog first (its Return would pick Exit).
        for _ in 0..<5 where resolveAccountDialog(id) { try? await Task.sleep(for: .seconds(3)) }
        guard terminals.isRunning(id) else { return }
        let custom = deck.settings.continueMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = given ?? (custom.isEmpty ? String(localized: "Continue where you left off.") : custom)
        let sentAt = Date()
        terminals.type(message + "\r", into: id)
        // With many sessions resuming at once, Claude can take a long while connecting MCP servers;
        // an Enter pressed meanwhile is lost and the message just sits in the input. Until a
        // UserPromptSubmit shows up, press Enter again — for up to ~45 s.
        for _ in 0..<15 {
            try? await Task.sleep(for: .seconds(3))
            guard terminals.isRunning(id) else { return }
            if let hook = hookStatuses[id], hook.updatedAt > sentAt, hook.event == "UserPromptSubmit" || hook.state != .idle { return }
            // A prompt on screen: Enter would pick its first option.
            if status(of: id).display.isBlocked { return }
            if resolveAccountDialog(id) { continue }
            terminals.type("\r", into: id)
        }
    }

    /// Waits for a hook event newer than `after` that leaves the session idle (e.g. compaction done).
    func waitUntilIdle(_ id: UUID, after: Date, timeout: Duration) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, terminals.isRunning(id) {
            if let hook = hookStatuses[id], hook.updatedAt > after, hook.state == .idle { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    func stop(_ id: UUID) {
        noteUserLayoutAction()
        // The owner's stop: never resumed automatically (AppModel+SessionCLIResume.swift).
        if terminals.isRunning(id) {
            deck.updateSession(id) { $0.stoppedBy = .owner }
            ownerStops.insert(id)
        }
        terminals.terminate(id)
    }

    private func terminalExited(_ id: UUID) {
        tailers[id]?.stop()
        tailers[id] = nil
        pendingCompact.remove(id)
        pendingContinue.remove(id)
        usageLimitHits[id] = nil
        pendingKicks[id] = nil
        // A message typed into the process that just ended can't be taken up any more: without
        // this, a relaunch within 45 s found it still "awaited" and the queue waited for an event.
        queueAwaiting[id] = nil
        deliveryMoved.remove(id)
        // On quit, prepareForQuit already recorded which sessions were open and working.
        guard !isQuitting else { return }
        // A restart (the user's, or the stall watch's) keeps the session's simulators.
        // So does the stall watch's count of nudges and restarts (the cap must hold across restarts).
        if !restartingSessions.contains(id) {
            releaseSimulators(of: id, reason: "the session ended")
            releaseSlots(of: id)
            stallTrackers[id] = nil
        }
        deck.updateSession(id) { $0.isOpen = false; $0.busyAtQuit = false; $0.helperHost = nil }
        // Ended without a session's `close` and not by the owner's Stop (/exit typed in the pane,
        // a crash): `exited`, which a message resumes only for a shared project's session. A
        // stale value from an earlier stop (a session reattached at launch keeps it) is replaced.
        // A restart or an account move starts it again right away (and `launch` clears this).
        let ownerStop = ownerStops.remove(id) != nil
        let before = stopperAtLaunch.removeValue(forKey: id)
        if deck.session(id)?.kind == .claude, !ownerStop, deck.session(id)?.stoppedBy != .agent,
           !restartingSessions.contains(id), !switchingAccounts.contains(id) {
            // Ended right after it started (a dialog it couldn't get past, a resume that failed):
            // it never ran, so whoever stopped it before still counts (a session's close stays
            // resumable by a message).
            let failedStart = launchedAt[id].map { Date().timeIntervalSince($0) < Self.failedStartWindow } ?? false
            let stopper: SessionStopper = failedStart ? (before ?? .exited) : .exited
            deck.updateSession(id) { $0.stoppedBy = stopper }
        }
        scheduleSave()
        onCountsChanged?()
    }

    /// A Claude session that ended at once because `claude` wasn't there (exit 127/126, usually the
    /// CLI replacing itself): started again the same way once the binary is back, a few times.
    private func retryMissingClaude(_ id: UUID, ranFor: TimeInterval) {
        let recent = missingClaudeAttempts[id].flatMap { Date().timeIntervalSince($0.at) < 300 ? $0.count : nil }
        let attempt = recent ?? 0
        guard !isQuitting, deck.session(id)?.kind == .claude,
              let request = lastLaunchRequest[id],
              let delay = MissingClaudeRetry.delay(attempt: attempt, ranFor: ranFor) else {
            missingClaudeAttempts[id] = nil
            return
        }
        missingClaudeAttempts[id] = (attempt + 1, Date())
        // Whoever stops it meanwhile (Stop, a session's close, a remove) wins over the retry.
        let stopperNow = deck.session(id)?.stoppedBy
        logAgent("ClaudeDeck", inbound: false, "claude not found when \(deck.session(id)?.name ?? id.uuidString) started (exit 126/127, CLI updating?): trying again in \(Int(delay)) s (\(attempt + 1)/\(MissingClaudeRetry.delays.count))")
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            // The update may have moved it (npm → native installer): look it up again.
            let found = await Task.detached(operation: { ShellEnvironment.resolveClaude() }).value
            guard let self, !self.isQuitting, let session = self.deck.session(id), !self.terminals.isRunning(id),
                  session.stoppedBy == stopperNow, !self.ownerStops.contains(id) else { return }
            if let found { self.claudePath = found }
            self.cli.processExits[id] = nil
            // `launch` decides on the "continue" message from this (the failed start cleared it).
            if request.continues { self.deck.updateSession(id) { $0.busyAtQuit = true } }
            self.launch(id, resume: request.resume, automatic: request.automatic, resumeID: request.resumeID,
                        continueLatest: request.continueLatest)
        }
    }

    // MARK: Selection

    var selectedSessionID: UUID? {
        get { deck.selectedSessionID }
        set {
            noteUserLayoutAction()
            sidebarSelection = newValue
            if newValue != nil { tabs.selectSessions() } // a session was picked: show it
            // Picked with the mouse (sidebar row, waiting tray): type into it right away. Arrow keys
            // in the sidebar keep the focus there.
            if let newValue, NSApp.currentEvent.map({ Self.mouseEvents.contains($0.type) }) == true {
                focusTerminal(of: newValue)
            }
            guard deck.selectedSessionID != newValue || (newValue.map { !deck.panes.contains($0) } ?? false) else { return }
            deck.select(newValue)
            if let newValue {
                browsedProjectID = deck.session(newValue)?.projectID
                markSeen(newValue)
                // Selecting a session not yet started in this app run continues it automatically.
                // Sessions ended during this run (/exit, "End Session") wait for "Resume".
                if terminals.view(for: newValue) == nil { launch(newValue, resume: true) }
            }
            scheduleSave()
        }
    }

    /// The session currently in front of the user (app active + selected).
    var focusedSessionID: UUID? {
        NSApp.isActive && NSApp.keyWindow != nil ? deck.selectedSessionID : nil
    }

    /// Sessions whose terminal the user can currently see (all split panes of the active window).
    func isVisible(_ id: UUID) -> Bool {
        NSApp.isActive && NSApp.keyWindow != nil && deck.visiblePanes.contains(id)
    }

    // MARK: Split panes

    /// Shows a session in a new pane beside `anchor` (or the focused pane).
    func openBeside(_ id: UUID, anchor: UUID? = nil, before: Bool = false) {
        guard deck.openPane(id, besideOf: anchor, before: before) else {
            NSSound.beep()
            return
        }
        markSeen(id)
        if terminals.view(for: id) == nil { launch(id, resume: true) }
        scheduleSave()
    }

    func closePane(_ id: UUID) {
        deck.closePane(id)
        scheduleSave()
    }

    // MARK: Deck mutations

    /// Edits the deck. Pass `userInitiated: false` for changes the user didn't just make
    /// (automations, iCloud sync), so the sidebar holds back row moves while the pointer is there.
    func mutate(userInitiated: Bool = true, _ change: (inout DeckData) -> Void) {
        if userInitiated { noteUserLayoutAction() }
        change(&deck)
        scheduleSave()
    }

    @discardableResult
    func addProject(path: String) -> Project {
        let project = deck.addProject(path: path)
        scheduleSave()
        return project
    }

    @discardableResult
    func newSession(in projectID: UUID, resumeID: String? = nil, title: String? = nil,
                    startedBy: UUID? = nil, launchOptions: ClaudeLaunchOptions? = nil, account: String? = nil,
                    accountChosen: Bool = true) -> UUID? {
        var name: String?
        if let title, let project = deck.project(projectID) {
            name = "\(project.name) · \(title.prefix(30))"
        }
        guard let session = deck.addSession(to: projectID, claudeSessionID: resumeID, name: name) else { return nil }
        // `claudedeck new`: known before the first start, which passes the options to `claude`.
        if startedBy != nil || launchOptions != nil || account != nil {
            deck.updateSession(session.id) {
                $0.startedBy = startedBy
                $0.launchOptions = launchOptions
                $0.account = account
                $0.accountChoice = accountChosen ? account : nil
            }
        }
        launch(session.id, resume: resumeID != nil, resumeID: resumeID)
        selectedSessionID = session.id
        return session.id
    }

    /// A plain terminal in the project folder.
    @discardableResult
    func newShell(in projectID: UUID) -> UUID? {
        guard let session = deck.addSession(to: projectID, kind: .shell) else { return nil }
        launch(session.id, resume: false)
        selectedSessionID = session.id
        return session.id
    }

    @discardableResult
    func newCommandShell(in projectID: UUID, command: String) -> UUID? {
        guard let session = deck.addCommandShell(to: projectID, command: command) else { return nil }
        launch(session.id, resume: false)
        selectedSessionID = session.id
        return session.id
    }

    func newShellInSelectedProject() {
        if let projectID = selectedProjectID ?? deck.projects.first?.id { newShell(in: projectID) }
    }

    /// End and Remove: ends its process and drops it from the deck. Only the deck entry and what
    /// the app keeps in memory go: the Claude transcript (~/.claude/projects), the folder and any
    /// worktree stay. `userInitiated` false: a session's `claudedeck close`/`remove`, which isn't
    /// the owner arranging the layout.
    func removeSession(_ id: UUID, userInitiated: Bool = true) {
        if userInitiated { noteUserLayoutAction() }
        deck.handOverStartedSessions(of: id)
        terminals.terminate(id)
        terminals.discard(id)
        tailers[id]?.stop()
        tailers[id] = nil
        deck.removeSession(id)
        hookStatuses[id] = nil
        transcriptSignals[id] = nil
        usageLimitHits[id] = nil
        answeredAt[id] = nil
        seenAt[id] = nil
        launchedAt[id] = nil
        lastNotified[id] = nil
        pendingCompact.remove(id)
        pendingContinue.remove(id)
        usageLimitHits[id] = nil
        releaseSimulators(of: id, reason: "the session was closed")
        releaseSlots(of: id)
        stallTrackers[id] = nil
        cli.forget(id)
        saveCLITokens()
        scheduleSave()
        onCountsChanged?()
    }

    func removeProject(_ id: UUID) {
        for s in deck.sessions(in: id) { removeSession(s.id) }
        deck.removeProject(id)
        scheduleSave()
    }

    func renameSession(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        deck.updateSession(id) { $0.name = trimmed }
        // Running claude keeps its name until next start; /rename updates the live session.
        if deck.session(id)?.kind == .claude, terminals.isRunning(id), status(of: id).display.isIdle {
            terminals.type("/rename \(trimmed)\r", into: id)
        }
        scheduleSave()
    }

    // MARK: Permission actions support

    /// Prompts already denied from the app (see PermissionActions.swift): Esc leaves the state
    /// blocked until the transcript records the denial, and a second Esc would open the rewind picker.
    @ObservationIgnored var deniedPermissionStamps: [UUID: Date] = [:]

    // MARK: Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        // iCloud sync: stamp local project/group edits and write the shared file.
        if let synced = sync.prepareSave(deck) { deck = synced }
        try? store.save(deck)
        onSaved?()
    }
}

extension DisplayState {
    var activityValue: SessionActivity? {
        if case .activity(let a) = self { a } else { nil }
    }

    /// The Claude state a terminal's program status looks like (widget): blocked asks, a result is "your turn".
    var programActivity: SessionActivity? {
        switch program?.state {
        case .working?: .running
        case .blocked?: .needsAnswer
        case .finished?, .failed?: .idle
        case .service?, nil: nil
        }
    }
}
