import Foundation

public struct ProjectGroup: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var collapsed: Bool
    public var colorIndex: Int

    public init(id: UUID = UUID(), name: String, collapsed: Bool = false, colorIndex: Int = 0) {
        self.id = id
        self.name = name
        self.collapsed = collapsed
        self.colorIndex = colorIndex
    }
}

public struct Project: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var path: String
    public var name: String
    public var groupID: UUID?
    public var pinned: Bool
    public var collapsed: Bool
    /// Settings › Accounts: every session in this project runs on this account (an id from
    /// `DeckSettings.accounts`, or `default`) and is never moved to another one. nil: not pinned.
    public var account: String?
    /// The status line next to its name (`claudedeck project status`, ProjectStatus.swift).
    public var status: ProjectStatus?
    /// A coordinator project (owner only, from its context menu): its sessions may act on every
    /// project (e.g. set any project's status). nil: no.
    public var coordinator: Bool?
    /// `coordinator`, with nil as false; off is stored as nil.
    public var isCoordinator: Bool {
        get { coordinator ?? false }
        set { coordinator = newValue ? true : nil }
    }
    /// A shared (standing agent) project, e.g. a review gate other projects' leads send requests
    /// to: any session may `send` to its Claude sessions (typed, not a note), and a message or
    /// `resume` brings back one a session stopped, even when the caller didn't start it
    /// (SessionCLIShared.swift). Set by the owner (context menu) or `claudedeck project set`.
    /// nil: no.
    public var shared: Bool?
    /// `shared`, with nil as false; off is stored as nil.
    public var isShared: Bool {
        get { shared ?? false }
        set { shared = newValue ? true : nil }
    }

    public init(id: UUID = UUID(), path: String, name: String? = nil, groupID: UUID? = nil, pinned: Bool = false, collapsed: Bool = false) {
        self.id = id
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.groupID = groupID
        self.pinned = pinned
        self.collapsed = collapsed
    }
}

public enum SessionKind: String, Codable, Sendable {
    /// Runs `claude` (status via hooks).
    case claude
    /// A plain login shell in the project folder.
    case shell
}

/// A ClaudeDeck terminal slot. Its `id` is the `CLAUDEDECK_TERMINAL_ID`, stable across
/// app restarts so the hook files keep mapping to it after `claude --resume`.
public struct DeckSession: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var projectID: UUID
    public var name: String
    public var kind: SessionKind
    /// Last known Claude `session_id` (from hooks) — used for `--resume` on relaunch.
    public var claudeSessionID: String?
    /// Transcript of `claudeSessionID`; resume is only possible once it exists on disk.
    public var transcriptPath: String?
    public var createdAt: Date
    public var lastActivityAt: Date?
    /// Whether the terminal was running when the app last saved; such sessions are resumed on launch.
    public var isOpen: Bool
    /// Shell sessions: typed into the shell every time it starts (e.g. "yarn start").
    public var startupCommand: String?
    /// Shell sessions: start whenever the app launches, even if closed at quit.
    public var autoStart: Bool
    /// Claude sessions: Claude was working (not waiting on the user) when the app quit. Kept current
    /// while the app runs, so it also holds after a crash or a force quit.
    public var busyAtQuit: Bool
    /// Claude sessions started with `claude --worktree <name>` (own git worktree and branch).
    public var worktreeName: String?
    /// Directory Claude actually runs in (hook `cwd`), i.e. the worktree for worktree sessions.
    /// Transcripts are stored per cwd, so `--resume` must run here.
    public var workingDirectory: String?
    /// GitHub issue or pull request linked to this session (see GitHubLink.swift).
    public var linkedWorkItem: LinkedWorkItem?
    /// Claude sessions: messages waiting for "your turn", sent one per turn, oldest first.
    public var queue: [QueuedPrompt] = []
    /// Shell sessions: show what the program in it is doing (OSC 7501 / shell integration, see
    /// ProgramStatus.swift). nil follows `DeckSettings.terminalProgramStatus`.
    public var showProgramStatus: Bool?
    /// Shell sessions: whether the terminal runs a service (dev server, watcher), set by hand.
    /// true: a running command shows as a service, never as working; false: never a service;
    /// nil: decided by whether it listens on a TCP port (TerminalService.swift).
    public var serviceOverride: Bool?
    /// Terminals a session opened with `claudedeck open`: that session (it may type into them).
    public var openedBy: UUID?
    /// Claude sessions another session started with `claudedeck new`: that session (it may type
    /// into this one without "May type into Claude"; counts toward the running cap).
    public var startedBy: UUID?
    /// Claude sessions `claudedeck new` started with a permission mode, allowed tools, a model or
    /// an effort (its flags or the project's preset): passed to `claude` on every start, resumes
    /// included (SessionCLILaunch.swift).
    public var launchOptions: ClaudeLaunchOptions?
    /// Shell sessions that are a ServerPlan server's terminal (its SSH session through the panel)
    /// instead of a local shell. Older versions read such a session as a plain terminal.
    public var serverPlanTerminal: ServerPlanTerminalTarget?
    /// Set while the session's process runs in the session helper (claudedeck-ptyd) instead of
    /// the app: on the next launch it is reattached if still alive, never resumed (PtydLaunchPlan).
    public var helperHost: PtydHost?
    /// Claude sessions: the Claude account it runs on (ClaudeAccounts.swift): an id from
    /// `DeckSettings.accounts`, or `default`. nil: not chosen yet (the default account; a fresh
    /// start picks one when there are other accounts).
    public var account: String?
    /// Never moved to another account automatically (Settings › Accounts).
    public var accountPinned: Bool = false
    /// Claude sessions: the account someone asked for (`new --account NAME`, "New Claude Session
    /// on Account", a move by hand or `account switch --to NAME`). nil: none, so the session
    /// belongs on the first account by priority with room and returns there (AccountPolicy).
    public var accountChoice: String?
    /// Claude sessions: who ended its process last (`claudedeck close` or the owner); nil once it
    /// runs again. Only sessions a session closed resume on their own for a message or an answer.
    public var stoppedBy: SessionStopper?
    /// Shell sessions that run a coding agent CLI other than Claude (TerminalAgent.swift). Older
    /// versions read such a session as a plain terminal.
    public var agent: TerminalAgent?
    /// Agent sessions: the options it was started with, used again on every start.
    public var agentOptions: TerminalAgentOptions?
    /// Agent sessions: the agent's conversation id, when known (resumes that conversation).
    public var agentConversationID: String?
    /// Agent terminals the owner opened: whether sessions of its project (and coordinator
    /// sessions) may type into it with `claudedeck send`. nil: yes (the default); only the owner
    /// sets it, from the session's menu (SessionCLI.delivery).
    public var agentsMayType: Bool?

    public init(id: UUID = UUID(), projectID: UUID, name: String, kind: SessionKind = .claude, claudeSessionID: String? = nil,
                createdAt: Date = Date(), lastActivityAt: Date? = nil, isOpen: Bool = true, worktreeName: String? = nil) {
        self.id = id
        self.projectID = projectID
        self.name = name
        self.kind = kind
        self.claudeSessionID = claudeSessionID
        self.transcriptPath = nil
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.isOpen = isOpen
        self.startupCommand = nil
        self.autoStart = false
        self.busyAtQuit = false
        self.worktreeName = worktreeName
        self.workingDirectory = nil
        self.linkedWorkItem = nil
    }
    /// Tolerant decoding: files written by older versions lack newer keys (e.g. `kind`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        projectID = try c.decode(UUID.self, forKey: .projectID)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(SessionKind.self, forKey: .kind) ?? .claude
        claudeSessionID = try c.decodeIfPresent(String.self, forKey: .claudeSessionID)
        transcriptPath = try c.decodeIfPresent(String.self, forKey: .transcriptPath)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastActivityAt = try c.decodeIfPresent(Date.self, forKey: .lastActivityAt)
        isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
        startupCommand = try c.decodeIfPresent(String.self, forKey: .startupCommand)
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? false
        busyAtQuit = try c.decodeIfPresent(Bool.self, forKey: .busyAtQuit) ?? false
        worktreeName = try c.decodeIfPresent(String.self, forKey: .worktreeName)
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        linkedWorkItem = try? c.decodeIfPresent(LinkedWorkItem.self, forKey: .linkedWorkItem)
        queue = (try? c.decodeIfPresent([QueuedPrompt].self, forKey: .queue)) ?? []
        showProgramStatus = try c.decodeIfPresent(Bool.self, forKey: .showProgramStatus)
        serviceOverride = try? c.decodeIfPresent(Bool.self, forKey: .serviceOverride)
        openedBy = try? c.decodeIfPresent(UUID.self, forKey: .openedBy)
        startedBy = try? c.decodeIfPresent(UUID.self, forKey: .startedBy)
        launchOptions = try? c.decodeIfPresent(ClaudeLaunchOptions.self, forKey: .launchOptions)
        serverPlanTerminal = try? c.decodeIfPresent(ServerPlanTerminalTarget.self, forKey: .serverPlanTerminal)
        helperHost = try? c.decodeIfPresent(PtydHost.self, forKey: .helperHost)
        account = try? c.decodeIfPresent(String.self, forKey: .account)
        accountPinned = (try? c.decodeIfPresent(Bool.self, forKey: .accountPinned)) ?? false
        accountChoice = try? c.decodeIfPresent(String.self, forKey: .accountChoice)
        stoppedBy = try? c.decodeIfPresent(SessionStopper.self, forKey: .stoppedBy)
        agent = try? c.decodeIfPresent(TerminalAgent.self, forKey: .agent)
        agentOptions = try? c.decodeIfPresent(TerminalAgentOptions.self, forKey: .agentOptions)
        agentConversationID = try? c.decodeIfPresent(String.self, forKey: .agentConversationID)
        agentsMayType = try? c.decodeIfPresent(Bool.self, forKey: .agentsMayType)
    }

    /// A terminal running a coding agent (`agent` set on a shell session).
    public var terminalAgent: TerminalAgent? { kind == .shell && serverPlanTerminal == nil ? agent : nil }

    /// An agent terminal (Codex, Antigravity) the owner opened himself, open to his agents
    /// unless he turned that off (`agentsMayType`).
    public var openToProjectAgents: Bool { terminalAgent != nil && openedBy == nil && (agentsMayType ?? true) }
}

/// The server a ServerPlan terminal session connects to.
public struct ServerPlanTerminalTarget: Codable, Sendable, Equatable {
    public var serverID: Int
    public var serverName: String
    /// Start `claude` in the remote shell once it's up.
    public var runClaude: Bool
    /// A shell inside this container instead of the server's (ServerPlan 1.5 `container_exec`).
    public var container: String?

    public init(serverID: Int, serverName: String, runClaude: Bool = false, container: String? = nil) {
        self.serverID = serverID
        self.serverName = serverName
        self.runClaude = runClaude
        self.container = container
    }

    /// What the panel's ticket asks for.
    public var command: ServerPlanTerminalCommand { container != nil ? .exec : runClaude ? .claude : .shell }
}


public enum AppTheme: String, Codable, Sendable, CaseIterable {
    case system, light, dark

    public var title: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
}

public struct DeckSettings: Codable, Sendable, Equatable {
    public var resumeOnLaunch = true
    /// After an automatic resume, send `/compact` when the context is over the threshold. Off by
    /// default: resumed sessions should simply carry on.
    public var compactOnResume = false
    /// Sessions that were working when the app quit always get the "continue" message when they
    /// resume. This also sends it to every other resumed session (even one waiting on the user).
    public var continueAllOnResume = false
    /// Legacy (before interrupted sessions always continued); only read to migrate to `continueAllOnResume`.
    public var continueAfterResume = false
    /// Legacy, see `continueAfterResume`.
    public var continueOnlyIfBusy = true
    /// Message to send; empty = the app's localized default.
    public var continueMessage = ""
    /// A session ClaudeDeck resumes comes back with Claude Code's Remote Control on whenever it
    /// had it on before (`claude --resume` reconnects it, whatever `remoteControlAtStartup`
    /// says): turn it off once, right after the resume (RemoteControl.swift). On by default; turned
    /// on by hand (`/remote-control`) it stays on until ClaudeDeck resumes the session again.
    public var keepRemoteControlOff = true
    /// A session that stopped on the plan's usage limit gets the "continue" message once the limit resets.
    public var continueAfterUsageLimit = true
    /// Transcripts bigger than this get `/compact` after an automatic resume.
    /// Legacy (transcript file size); kept so old settings files decode. Not used any more.
    public var compactThresholdKB = 800
    /// Resumed sessions whose context is above this many tokens get `/compact`.
    public var compactThresholdTokens = 200_000
    /// Live auto-compact: a running Claude session whose context passes this many tokens updates
    /// its HANDOFF and gets `/compact` at the end of its turn (`LiveCompact`). 0: off. A project's
    /// preset (`preset set --compact-at`) and the built-in list of standing agents override it.
    public var liveCompactTokens = LiveCompact.defaultTokens
    public var notifications = true
    public var bounceDock = true
    /// Terminal font size in points (⌘+ / ⌘- / ⌘0).
    public var terminalFontSize: Double = DeckSettings.defaultFontSize
    public static let defaultFontSize: Double = 13
    public static let fontSizeRange: ClosedRange<Double> = 9...32
    public var theme: AppTheme = .system
    /// ⌘Q asks first while terminals are running.
    public var confirmQuit = true
    /// Closing the window hides the Dock icon; the app lives in the menu bar.
    public var hideDockWhenClosed = false
    /// Sync projects and groups through iCloud Drive (see DeckSync).
    public var iCloudSync = false
    /// Give Claude sessions the Pencil (Pen.app) MCP server. Only takes effect when Pen.app is installed.
    public var pencilMCP = true
    /// Double-clicking a text file in the Files panel opens it in the built-in editor window.
    public var openFilesInBuiltInEditor = true
    /// Built-in editor font size in points.
    public var editorFontSize: Double = DeckSettings.defaultFontSize
    /// Built-in editor soft wrap.
    public var editorWrapLines = true
    /// Files open in their own editor windows instead of tabs in the main window.
    public var openFilesInSeparateWindow = false
    /// Remote mode, host side: other Macs may connect over Tailscale (RemoteController).
    public var remoteHost = false
    /// Remote mode, remote side: show a paired Mac's sessions in the sidebar.
    public var remoteClient = false
    /// Remote mode, host side: also reachable on the local network (Bonjour), not only Tailscale.
    public var remoteLAN = false
    /// Remote mode, host side: the addresses devices should try, in order (Settings › Remote ›
    /// Addresses). Empty: what the Mac finds (Tailscale, then this network). Published to every
    /// paired device, ahead of the found ones.
    public var remoteAddresses: [String] = []
    /// Agents to ask about a session (Grok bots through the xAI API, or webhooks); see Agents.swift.
    public var agents: [AgentProfile] = []
    /// The agents' local API (127.0.0.1 only; the token is in the keychain).
    public var agentAPIEnabled = false
    public var agentAPIPort = 47647
    /// `claudedeck` in every terminal ClaudeDeck starts (SessionCLI), through the local API. Off:
    /// no environment for it and its routes answer 404.
    public var sessionCLIEnabled = false
    /// `claudedeck send` may type into another Claude session; off, the text becomes a note.
    public var sessionsMayTypeIntoClaude = false
    /// `claudedeck project add` and `claudedeck new`: sessions add projects and start Claude
    /// sessions on their own (rate-limited, capped, logged). Off by default.
    public var sessionsMayStartSessions = false
    /// `claudedeck new --permission-mode bypassPermissions` (or a preset with it): sessions may
    /// start Claude sessions that skip every permission prompt. Off by default; off, such a
    /// start is refused (`bypass_off`) and a session that had it starts in the default mode.
    public var sessionsMayBypassPermissions = false
    /// `claudedeck server …`: sessions use ServerPlan through the app (never its token). Off by default.
    public var sessionsMayUseServerPlan = false
    /// How long an owner approval (a ServerPlan gate, a domain purchase) waits for an answer
    /// before it's refused. 24 hours by default.
    public var approvalWait = ApprovalWait.day
    /// `claudedeck sim acquire`: sessions reserve simulators of their own (ClaudeDeck creates and
    /// boots them; never the user's own devices). Off by default.
    public var sessionsMayUseSimulators = false
    /// Released (or their session ended): shut down the simulators ClaudeDeck created.
    public var simulatorsShutDownOnRelease = true
    /// Pool simulators booted with nobody holding them are shut down after this many minutes
    /// (SimulatorIdleShutdown); 0 leaves them running.
    public var simulatorsIdleShutdownMinutes = 10
    /// `sim acquire` slims the simulators it hands out with simslim (SimSlim.swift), when installed.
    public var simulatorsSlim = true
    /// Coding agents other than Claude (TerminalAgent.swift) may be started: off hides them from
    /// the menus and the phone, refuses `claudedeck new --agent` and `claudedeck agy|codex run`, and
    /// stops reading their quota. Their existing terminals stay.
    public var antigravityEnabled = true
    public var codexEnabled = true
    /// Stall detection for sessions other sessions started (StallWatch). Off by default.
    public var stallWatch = StallSettings()
    /// `claudedeck close`: a session may end itself and the sessions it started (never the
    /// owner's). Off by default.
    public var sessionsMayCloseSessions = false
    /// A session closed with `claudedeck close` is also removed from the deck (like the owner's
    /// End and Remove; its Claude transcript is kept) unless the call says `--keep`. On by default.
    public var removeClosedSessions = true
    /// `claudedeck restart` (and `send`) on the terminals with a startup command in the caller's
    /// own project, e.g. a dev server it needs to restart after a change. Off by default; a
    /// session's own terminals need no setting.
    public var sessionsMayRestartProjectTerminals = false
    /// A session that closes or removes one it started (or the closed one itself) also queues a
    /// one-line message for the starter. Off by default: the starter knows when it closes a child,
    /// and the close is in the Activity Log either way (never a note for the owner).
    public var tellStarterOnClose = false
    /// A stopped Claude session a session closed (never one the owner stopped) is resumed when
    /// `claudedeck send` or the owner's answer to its `claudedeck decide` question is for it, and
    /// gets that as its first message. On by default; under the running cap and the Mac's load.
    public var autoResumeOnDelivery = true
    /// The cap on Claude sessions started with `claudedeck new` running at once (1–40).
    public var maxStartedSessions = SessionCLI.maxRunningStarted
    /// A session started with `claudedeck new` finishing its turn is news for the session that
    /// started it (which waits on it), not for the user: no notification, not "your turn".
    public var startedSessionsTurnGoesToStarter = true
    /// Agents that signed themselves up through the local API (AgentRegistry): pending ones wait
    /// for the user; approved ones are in `agents` too.
    public var agentRegistrations: [AgentRegistration] = []
    /// Plain terminals show their program's status (working, needs input, finished, failed) unless
    /// the terminal says otherwise (`DeckSession.showProgramStatus`). Off: terminals are just terminals.
    public var terminalProgramStatus = false
    /// The Simulators tab (File › Simulators…): iOS, watchOS and visionOS simulators with their
    /// memory and the sessions using them. Off by default.
    public var simulators = false
    /// ServerPlan panel address (Settings › ServerPlan); the token is in the keychain. Empty: off.
    public var serverPlanURL = ""
    /// The sidebar lists a project's ServerPlan projects (same folder or a subfolder) under it.
    public var serverPlanProjectRows = true
    /// Settings › ServerPlan "Namecheap balance alert (USD)": the low-balance notice's threshold
    /// when the panel has none of its own (v1.4 panels). 0: off.
    public var serverPlanBalanceAlert: Double = 20
    /// Settings › ServerPlan "Notify about container problems": a container that crashed, ran out
    /// of memory, went unhealthy or keeps restarting (`container_events`). On by default.
    public var serverPlanContainerAlerts = true
    /// New sessions run in the session helper (claudedeck-ptyd) and keep running when the app
    /// quits, crashes or updates; the app reattaches at launch. Off by default.
    public var keepSessionsRunning = false
    /// Turned off with "keep them until they end": the helper's launch agent is removed once its
    /// last session has ended.
    public var retireSessionHelper = false
    /// Settings › Accounts: Claude accounts besides the default one (ClaudeAccounts.swift).
    public var accounts: [ClaudeAccount] = []
    /// Account ids (and `default`) in priority order; see `ClaudeAccounts.order`.
    public var accountOrder: [String] = []
    /// The account new sessions start on: `default`, `auto` (the first by priority with
    /// headroom) or an account's id.
    public var newSessionAccount: String = ClaudeAccounts.defaultID
    /// A session that hits the usage limit: stays (off), the owner is told (notify) or it moves
    /// to another account (auto). Off by default.
    public var accountSwitchMode: AccountSwitchMode = .off
    /// An account with a window at or above this percent counts as near its limit: new sessions
    /// and switches avoid it. 0: never.
    public var accountNearLimitPercent: Double = 95
    /// The main account and the projects kept on it (AccountReserve): default account, 90 %, AppFactory.
    public var accountReserve = AccountReserve()
    /// Settings › Resources: the load monitor's thresholds, throttling and build slots (SystemLoad.swift).
    public var load = LoadSettings()

    /// `accounts` and `default` in priority order.
    public var accountPriority: [String] { ClaudeAccounts.order(saved: accountOrder, accounts: accounts) }

    public func account(_ id: String?) -> ClaudeAccount? {
        guard let id else { return nil }
        return accounts.first { $0.id == id }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DeckSettings()
        resumeOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .resumeOnLaunch) ?? d.resumeOnLaunch
        compactOnResume = try c.decodeIfPresent(Bool.self, forKey: .compactOnResume) ?? d.compactOnResume
        continueAfterResume = try c.decodeIfPresent(Bool.self, forKey: .continueAfterResume) ?? d.continueAfterResume
        continueOnlyIfBusy = try c.decodeIfPresent(Bool.self, forKey: .continueOnlyIfBusy) ?? d.continueOnlyIfBusy
        continueMessage = try c.decodeIfPresent(String.self, forKey: .continueMessage) ?? d.continueMessage
        keepRemoteControlOff = try c.decodeIfPresent(Bool.self, forKey: .keepRemoteControlOff) ?? d.keepRemoteControlOff
        // "Continue every resumed session" used to be continueAfterResume without continueOnlyIfBusy.
        continueAllOnResume = try c.decodeIfPresent(Bool.self, forKey: .continueAllOnResume)
            ?? (continueAfterResume && !continueOnlyIfBusy)
        continueAfterUsageLimit = try c.decodeIfPresent(Bool.self, forKey: .continueAfterUsageLimit) ?? d.continueAfterUsageLimit
        compactThresholdKB = try c.decodeIfPresent(Int.self, forKey: .compactThresholdKB) ?? d.compactThresholdKB
        compactThresholdTokens = try c.decodeIfPresent(Int.self, forKey: .compactThresholdTokens) ?? d.compactThresholdTokens
        liveCompactTokens = (try? c.decodeIfPresent(Int.self, forKey: .liveCompactTokens)) ?? d.liveCompactTokens
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? d.notifications
        bounceDock = try c.decodeIfPresent(Bool.self, forKey: .bounceDock) ?? d.bounceDock
        terminalFontSize = try c.decodeIfPresent(Double.self, forKey: .terminalFontSize) ?? d.terminalFontSize
        theme = (try? c.decodeIfPresent(AppTheme.self, forKey: .theme)) ?? d.theme
        confirmQuit = try c.decodeIfPresent(Bool.self, forKey: .confirmQuit) ?? d.confirmQuit
        hideDockWhenClosed = try c.decodeIfPresent(Bool.self, forKey: .hideDockWhenClosed) ?? d.hideDockWhenClosed
        iCloudSync = try c.decodeIfPresent(Bool.self, forKey: .iCloudSync) ?? d.iCloudSync
        pencilMCP = try c.decodeIfPresent(Bool.self, forKey: .pencilMCP) ?? d.pencilMCP
        openFilesInBuiltInEditor = try c.decodeIfPresent(Bool.self, forKey: .openFilesInBuiltInEditor) ?? d.openFilesInBuiltInEditor
        editorFontSize = try c.decodeIfPresent(Double.self, forKey: .editorFontSize) ?? d.editorFontSize
        editorWrapLines = try c.decodeIfPresent(Bool.self, forKey: .editorWrapLines) ?? d.editorWrapLines
        openFilesInSeparateWindow = try c.decodeIfPresent(Bool.self, forKey: .openFilesInSeparateWindow) ?? d.openFilesInSeparateWindow
        remoteHost = try c.decodeIfPresent(Bool.self, forKey: .remoteHost) ?? d.remoteHost
        remoteClient = try c.decodeIfPresent(Bool.self, forKey: .remoteClient) ?? d.remoteClient
        remoteLAN = try c.decodeIfPresent(Bool.self, forKey: .remoteLAN) ?? d.remoteLAN
        remoteAddresses = try c.decodeIfPresent([String].self, forKey: .remoteAddresses) ?? d.remoteAddresses
        agents = (try? c.decodeIfPresent([AgentProfile].self, forKey: .agents)) ?? d.agents
        agentAPIEnabled = try c.decodeIfPresent(Bool.self, forKey: .agentAPIEnabled) ?? d.agentAPIEnabled
        agentAPIPort = try c.decodeIfPresent(Int.self, forKey: .agentAPIPort) ?? d.agentAPIPort
        sessionCLIEnabled = try c.decodeIfPresent(Bool.self, forKey: .sessionCLIEnabled) ?? d.sessionCLIEnabled
        sessionsMayTypeIntoClaude = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayTypeIntoClaude) ?? d.sessionsMayTypeIntoClaude
        sessionsMayStartSessions = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayStartSessions) ?? d.sessionsMayStartSessions
        sessionsMayBypassPermissions = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayBypassPermissions) ?? d.sessionsMayBypassPermissions
        sessionsMayUseServerPlan = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayUseServerPlan) ?? d.sessionsMayUseServerPlan
        approvalWait = (try? c.decodeIfPresent(ApprovalWait.self, forKey: .approvalWait)) ?? d.approvalWait
        sessionsMayUseSimulators = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayUseSimulators) ?? d.sessionsMayUseSimulators
        simulatorsShutDownOnRelease = try c.decodeIfPresent(Bool.self, forKey: .simulatorsShutDownOnRelease) ?? d.simulatorsShutDownOnRelease
        simulatorsSlim = try c.decodeIfPresent(Bool.self, forKey: .simulatorsSlim) ?? d.simulatorsSlim
        antigravityEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .antigravityEnabled)) ?? d.antigravityEnabled
        codexEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .codexEnabled)) ?? d.codexEnabled
        simulatorsIdleShutdownMinutes = (try? c.decodeIfPresent(Int.self, forKey: .simulatorsIdleShutdownMinutes))
            .flatMap { $0 }.map { min(max($0, 0), 240) } ?? d.simulatorsIdleShutdownMinutes
        stallWatch = (try? c.decodeIfPresent(StallSettings.self, forKey: .stallWatch)) ?? d.stallWatch
        sessionsMayCloseSessions = try c.decodeIfPresent(Bool.self, forKey: .sessionsMayCloseSessions) ?? d.sessionsMayCloseSessions
        removeClosedSessions = try c.decodeIfPresent(Bool.self, forKey: .removeClosedSessions) ?? d.removeClosedSessions
        sessionsMayRestartProjectTerminals = (try? c.decodeIfPresent(Bool.self, forKey: .sessionsMayRestartProjectTerminals))
            ?? d.sessionsMayRestartProjectTerminals
        tellStarterOnClose = (try? c.decodeIfPresent(Bool.self, forKey: .tellStarterOnClose)) ?? d.tellStarterOnClose
        autoResumeOnDelivery = (try? c.decodeIfPresent(Bool.self, forKey: .autoResumeOnDelivery)) ?? d.autoResumeOnDelivery
        startedSessionsTurnGoesToStarter = try c.decodeIfPresent(Bool.self, forKey: .startedSessionsTurnGoesToStarter) ?? d.startedSessionsTurnGoesToStarter
        maxStartedSessions = min(max(try c.decodeIfPresent(Int.self, forKey: .maxStartedSessions) ?? d.maxStartedSessions, 1), 40)
        agentRegistrations = (try? c.decodeIfPresent([AgentRegistration].self, forKey: .agentRegistrations)) ?? d.agentRegistrations
        // Agents approved before profiles kept a description: the one they registered with.
        for index in agents.indices where agents[index].description.isEmpty {
            if let registered = agentRegistrations.first(where: { $0.id == agents[index].id }) {
                agents[index].description = registered.description
            }
        }
        terminalProgramStatus = try c.decodeIfPresent(Bool.self, forKey: .terminalProgramStatus) ?? d.terminalProgramStatus
        simulators = try c.decodeIfPresent(Bool.self, forKey: .simulators) ?? d.simulators
        serverPlanURL = (try? c.decodeIfPresent(String.self, forKey: .serverPlanURL)) ?? d.serverPlanURL
        serverPlanProjectRows = try c.decodeIfPresent(Bool.self, forKey: .serverPlanProjectRows) ?? d.serverPlanProjectRows
        serverPlanBalanceAlert = max(0, (try? c.decodeIfPresent(Double.self, forKey: .serverPlanBalanceAlert)) ?? d.serverPlanBalanceAlert)
        serverPlanContainerAlerts = (try? c.decodeIfPresent(Bool.self, forKey: .serverPlanContainerAlerts)) ?? d.serverPlanContainerAlerts
        keepSessionsRunning = try c.decodeIfPresent(Bool.self, forKey: .keepSessionsRunning) ?? d.keepSessionsRunning
        retireSessionHelper = try c.decodeIfPresent(Bool.self, forKey: .retireSessionHelper) ?? d.retireSessionHelper
        accounts = (try? c.decodeIfPresent([Lossy<ClaudeAccount>].self, forKey: .accounts))?.compactMap(\.value) ?? d.accounts
        accountOrder = (try? c.decodeIfPresent([String].self, forKey: .accountOrder)) ?? d.accountOrder
        newSessionAccount = (try? c.decodeIfPresent(String.self, forKey: .newSessionAccount)) ?? d.newSessionAccount
        accountSwitchMode = (try? c.decodeIfPresent(AccountSwitchMode.self, forKey: .accountSwitchMode)) ?? d.accountSwitchMode
        accountNearLimitPercent = (try? c.decodeIfPresent(Double.self, forKey: .accountNearLimitPercent)) ?? d.accountNearLimitPercent
        accountReserve = (try? c.decodeIfPresent(AccountReserve.self, forKey: .accountReserve)) ?? d.accountReserve
        load = (try? c.decodeIfPresent(LoadSettings.self, forKey: .load)) ?? d.load
    }
}

/// Everything ClaudeDeck persists, stored as one JSON file in Application Support.
public struct DeckData: Codable, Sendable, Equatable {
    public var version = 1
    public var groups: [ProjectGroup] = []
    public var projects: [Project] = []
    public var sessions: [DeckSession] = []
    public var settings = DeckSettings()
    public var selectedSessionID: UUID?
    /// Sessions shown side by side in the detail area, left to right.
    public var panes: [UUID] = []
    /// iCloud sync bookkeeping (per-item stamps, local tombstones). See DeckSync.
    public var syncState = DeckSyncState()
    /// Saved prompts that start sessions on a schedule (see Automations.swift).
    public var automations: [Automation] = []
    /// Recent automation runs, newest `maxRunsPerAutomation` per automation.
    public var automationRuns: [AutomationRun] = []
    /// "Fix with Claude" requests for failed CI check runs (see GitHubInbox.swift).
    public var ciRepairRequests: [CIRepairRequest] = []
    /// "Fix with Claude" requests for failed ServerPlan deploys (see ServerPlanRepair.swift).
    public var deployRepairRequests: [DeployRepairRequest] = []
    /// ServerPlan failures the owner cleared from the sidebar or the phone (local only: nothing
    /// is removed on the panel). See ServerPlanRepair.swift.
    public var dismissedServerIssues: [DismissedServerIssue] = []
    /// `claudedeck preset set`: per project, the options for sessions `claudedeck new` starts there.
    public var cliPresets: [CLIPreset] = []
    /// `claudedeck new --queue`: starts waiting for room (and recently finished ones).
    public var cliQueue: [CLIQueuedStart] = []
    /// Claude sessions a session removed from the list, restorable by `claudedeck resume` for
    /// 30 days (SessionCLIResume.swift).
    public var removedSessions: [SessionTombstone] = []

    public static let maxPanes = 4

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        groups = try c.decodeIfPresent([ProjectGroup].self, forKey: .groups) ?? []
        projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? []
        sessions = try c.decodeIfPresent([DeckSession].self, forKey: .sessions) ?? []
        settings = try c.decodeIfPresent(DeckSettings.self, forKey: .settings) ?? DeckSettings()
        selectedSessionID = try c.decodeIfPresent(UUID.self, forKey: .selectedSessionID)
        panes = try c.decodeIfPresent([UUID].self, forKey: .panes) ?? []
        syncState = try c.decodeIfPresent(DeckSyncState.self, forKey: .syncState) ?? DeckSyncState()
        automations = try c.decodeIfPresent([Automation].self, forKey: .automations) ?? []
        automationRuns = try c.decodeIfPresent([AutomationRun].self, forKey: .automationRuns) ?? []
        ciRepairRequests = (try? c.decodeIfPresent([Lossy<CIRepairRequest>].self, forKey: .ciRepairRequests))?.compactMap(\.value) ?? []
        deployRepairRequests = (try? c.decodeIfPresent([Lossy<DeployRepairRequest>].self, forKey: .deployRepairRequests))?.compactMap(\.value) ?? []
        dismissedServerIssues = (try? c.decodeIfPresent([Lossy<DismissedServerIssue>].self, forKey: .dismissedServerIssues))?.compactMap(\.value) ?? []
        cliPresets = (try? c.decodeIfPresent([Lossy<CLIPreset>].self, forKey: .cliPresets))?.compactMap(\.value) ?? []
        cliQueue = (try? c.decodeIfPresent([Lossy<CLIQueuedStart>].self, forKey: .cliQueue))?.compactMap(\.value) ?? []
        removedSessions = (try? c.decodeIfPresent([Lossy<SessionTombstone>].self, forKey: .removedSessions))?.compactMap(\.value) ?? []
    }

    // MARK: Mutations

    @discardableResult
    public mutating func addProject(path: String) -> Project {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let existing = projects.first(where: { $0.path == normalized }) { return existing }
        let project = Project(path: normalized)
        projects.append(project)
        return project
    }

    public mutating func removeProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        sessions.removeAll { $0.projectID == id }
    }

    /// New session named after the project: "app", then "app · 2", "app · 3"…
    /// Shell sessions: "app · terminal", "app · terminal 2"…
    @discardableResult
    public mutating func addSession(to projectID: UUID, kind: SessionKind = .claude, claudeSessionID: String? = nil, name: String? = nil) -> DeckSession? {
        guard let project = projects.first(where: { $0.id == projectID }) else { return nil }
        let session = DeckSession(
            projectID: projectID,
            name: name ?? (kind == .shell ? nextShellName(for: project) : nextSessionName(for: project)),
            kind: kind,
            claudeSessionID: kind == .claude ? claudeSessionID : nil
        )
        sessions.append(session)
        return session
    }

    /// A terminal that runs a coding agent (TerminalAgent.swift), named "<project> · <Agent>".
    public mutating func addAgentSession(to projectID: UUID, agent: TerminalAgent, name: String? = nil,
                                         options: TerminalAgentOptions? = nil) -> DeckSession? {
        guard let project = projects.first(where: { $0.id == projectID }) else { return nil }
        var session = DeckSession(projectID: projectID, name: name ?? nextAgentName(agent, for: project), kind: .shell)
        session.agent = agent
        session.agentOptions = options.flatMap { $0.isEmpty ? nil : $0 }
        sessions.append(session)
        return session
    }

    public func nextAgentName(_ agent: TerminalAgent, for project: Project) -> String {
        let taken = Set(sessions.filter { $0.projectID == project.id }.map(\.name))
        let base = "\(project.name) · \(agent.displayName)"
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    public func nextSessionName(for project: Project) -> String {
        let taken = Set(sessions.filter { $0.projectID == project.id }.map(\.name))
        if !taken.contains(project.name) { return project.name }
        var n = 2
        while taken.contains("\(project.name) · \(n)") { n += 1 }
        return "\(project.name) · \(n)"
    }

    /// The Claude session id to pass to `--resume`, if its transcript exists.
    public func resumableID(for id: UUID, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        guard let session = session(id), let sid = session.claudeSessionID else { return nil }
        // Deleted worktree: claude can't find the transcript from any other directory.
        if let wd = session.workingDirectory, !fileExists(wd) { return nil }
        guard let path = transcriptPath(for: id), fileExists(path) else { return nil }
        return sid
    }

    /// A Claude session that never reached Claude's SessionStart (its first start failed, e.g.
    /// `claude` was missing while the CLI updated itself): no conversation to lose, so "resume"
    /// starts it afresh.
    public func neverStarted(_ id: UUID) -> Bool {
        guard let session = session(id) else { return false }
        return session.kind == .claude && session.claudeSessionID == nil && session.transcriptPath == nil
    }

    /// `resumableID`, or a session that never started (resumed by starting it afresh).
    public func canResumeOrStart(_ id: UUID) -> Bool {
        resumableID(for: id) != nil || neverStarted(id)
    }

    /// Where the session's Claude transcript is (or would be), from the hook or its folder and id.
    public func transcriptPath(for id: UUID) -> String? {
        guard let session = session(id) else { return nil }
        if let path = session.transcriptPath { return path }
        guard let sid = session.claudeSessionID,
              let cwd = session.workingDirectory ?? project(session.projectID)?.path else { return nil }
        return TranscriptIndex.defaultRoot().appending(path: Transcript.projectDirectoryName(for: cwd)).appending(path: "\(sid).jsonl").path
    }

    // MARK: Worktree sessions

    private static func isWorktreeNameCharacter(_ ch: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(ch) || ("A"..."Z").contains(ch) || ("0"..."9").contains(ch) || ch == "." || ch == "_" || ch == "-"
    }

    /// A name `claude --worktree` / git accept: only [A-Za-z0-9._-], not starting with "." or "-",
    /// no "..", not ending in "." or ".lock".
    public static func isValidWorktreeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."), !name.hasPrefix("-"), !name.contains(".."),
              !name.hasSuffix("."), !name.hasSuffix(".lock") else { return false }
        return name.unicodeScalars.allSatisfy(isWorktreeNameCharacter)
    }

    /// Default worktree name: "<project>-2", "<project>-3"…, skipping the project's other worktree
    /// sessions and `existing` (e.g. folders already in `.claude/worktrees`). Other characters become "-".
    public func nextWorktreeName(for project: Project, existing: Set<String> = []) -> String {
        var base = String(String.UnicodeScalarView(project.name.unicodeScalars.map {
            Self.isWorktreeNameCharacter($0) && $0 != "." ? $0 : "-"
        }))
        while base.hasPrefix("-") { base.removeFirst() }
        if base.isEmpty { base = "worktree" }
        let taken = existing.union(sessions.filter { $0.projectID == project.id }.compactMap(\.worktreeName))
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    /// A Claude session that runs in its own git worktree: "app · app-2".
    @discardableResult
    public mutating func addWorktreeSession(to projectID: UUID, worktreeName: String) -> DeckSession? {
        guard let project = project(projectID) else { return nil }
        let taken = Set(sessions.filter { $0.projectID == projectID }.map(\.name))
        var name = "\(project.name) · \(worktreeName)"
        var n = 2
        while taken.contains(name) { name = "\(project.name) · \(worktreeName) \(n)"; n += 1 }
        guard var session = addSession(to: projectID, name: name) else { return nil }
        updateSession(session.id) { $0.worktreeName = worktreeName }
        session.worktreeName = worktreeName
        return session
    }

    /// A terminal that runs `command` on start and auto-starts with the app: "app · yarn start".
    @discardableResult
    public mutating func addCommandShell(to projectID: UUID, command: String) -> DeckSession? {
        guard let project = project(projectID) else { return nil }
        let taken = Set(sessions.filter { $0.projectID == projectID }.map(\.name))
        var name = "\(project.name) · \(command.prefix(40))"
        var n = 2
        while taken.contains(name) { name = "\(project.name) · \(command.prefix(40)) \(n)"; n += 1 }
        guard var session = addSession(to: projectID, kind: .shell, name: name) else { return nil }
        updateSession(session.id) {
            $0.startupCommand = command
            $0.autoStart = true
        }
        session.startupCommand = command
        session.autoStart = true
        return session
    }

    /// Whether a plain terminal shows its program's status: its own switch, else the global default.
    public func showsProgramStatus(_ id: UUID) -> Bool {
        guard let session = session(id), session.kind == .shell else { return false }
        // An agent's status is its program status: always on.
        if session.terminalAgent != nil { return true }
        return session.showProgramStatus ?? settings.terminalProgramStatus
    }

    /// Sessions to start when the app launches. Terminals with a startup command follow only their
    /// own "auto start" switch (off = never started on launch, even if open at quit); everything
    /// else comes back if it was open at quit and resuming is enabled.
    public func sessionsToStartOnLaunch(resumeOpen: Bool) -> [DeckSession] {
        sessions.filter { s in
            if s.kind == .shell, s.startupCommand != nil { return s.autoStart }
            return resumeOpen && s.isOpen
        }
    }

    public func nextShellName(for project: Project) -> String {
        let taken = Set(sessions.filter { $0.projectID == project.id }.map(\.name))
        let base = "\(project.name) · terminal"
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Before `id` leaves the deck: the sessions it started count as started by its own starter,
    /// so that one can still close them (`SessionCLI.mayClose`). A session the owner started has
    /// no starter: then nothing changes (they never turn into the owner's own sessions).
    public mutating func handOverStartedSessions(of id: UUID) {
        guard let parent = session(id)?.startedBy else { return }
        for index in sessions.indices where sessions[index].startedBy == id {
            sessions[index].startedBy = parent == sessions[index].id ? nil : parent
        }
        // Removed ones it started too, so the same session can still resume them.
        for index in removedSessions.indices where removedSessions[index].startedBy == id {
            removedSessions[index].startedBy = parent == removedSessions[index].id ? nil : parent
        }
    }

    public mutating func removeSession(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        closePane(id)
        if selectedSessionID == id { selectedSessionID = panes.first }
    }

    // MARK: Split panes

    /// Selecting a session: focus its pane if visible, else show it in the focused pane.
    public mutating func select(_ id: UUID?) {
        defer { selectedSessionID = id }
        guard let id else { return }
        if panes.contains(id) { return }
        if let focused = selectedSessionID, let i = panes.firstIndex(of: focused) {
            panes[i] = id
        } else if panes.isEmpty {
            panes = [id]
        } else {
            panes[panes.count - 1] = id
        }
    }

    /// Adds a pane next to `anchor` (default: the focused pane). Returns false when full.
    @discardableResult
    public mutating func openPane(_ id: UUID, besideOf anchor: UUID? = nil, before: Bool = false) -> Bool {
        if panes.isEmpty, let current = selectedSessionID, current != id { panes = [current] }
        if let existing = panes.firstIndex(of: id) {
            // Moving an already visible session next to another pane.
            guard let anchor, anchor != id, panes.contains(anchor) else { selectedSessionID = id; return true }
            panes.remove(at: existing)
            let a = panes.firstIndex(of: anchor)!
            panes.insert(id, at: before ? a : a + 1)
            selectedSessionID = id
            return true
        }
        guard panes.count < Self.maxPanes else { return false }
        let target = anchor ?? selectedSessionID
        if let target, let a = panes.firstIndex(of: target) {
            panes.insert(id, at: before ? a : a + 1)
        } else {
            panes.append(id)
        }
        selectedSessionID = id
        return true
    }

    public mutating func closePane(_ id: UUID) {
        guard let i = panes.firstIndex(of: id) else { return }
        panes.remove(at: i)
        if selectedSessionID == id {
            selectedSessionID = panes.isEmpty ? nil : panes[min(i, panes.count - 1)]
        }
    }

    /// Visible panes, dropping ids of sessions that no longer exist.
    public var visiblePanes: [UUID] {
        let valid = panes.filter { id in sessions.contains { $0.id == id } }
        if !valid.isEmpty { return valid }
        return selectedSessionID.map { [$0] } ?? []
    }

    public mutating func updateSession(_ id: UUID, _ change: (inout DeckSession) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[i])
    }

    public mutating func updateProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        change(&projects[i])
    }

    /// The project's folder moved (`ProjectFolderRename`): its path, its sessions' working
    /// directories and transcripts follow.
    public mutating func relocateProject(_ id: UUID, from old: String, to new: String, transcripts: [String: String]) {
        updateProject(id) { $0.path = new }
        for index in sessions.indices where sessions[index].projectID == id {
            if let directory = sessions[index].workingDirectory, let moved = ProjectFolderRename.moved(directory, from: old, to: new) {
                sessions[index].workingDirectory = moved
            }
            if let transcript = sessions[index].transcriptPath {
                for (from, to) in transcripts {
                    if let moved = ProjectFolderRename.moved(transcript, from: from, to: to) {
                        sessions[index].transcriptPath = moved
                        break
                    }
                }
            }
        }
    }

    @discardableResult
    public mutating func addGroup(name: String) -> ProjectGroup {
        let group = ProjectGroup(name: name, colorIndex: groups.count % 8)
        groups.append(group)
        return group
    }

    public mutating func removeGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        for i in projects.indices where projects[i].groupID == id { projects[i].groupID = nil }
    }

    public mutating func updateGroup(_ id: UUID, _ change: (inout ProjectGroup) -> Void) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        change(&groups[i])
    }

    public func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
    public func session(_ id: UUID) -> DeckSession? { sessions.first { $0.id == id } }
    public func sessions(in projectID: UUID) -> [DeckSession] { sessions.filter { $0.projectID == projectID } }

    // MARK: Sidebar sections (MonoCode layout: Pinned / Groups / Projects)

    public struct Sections: Equatable, Sendable {
        public var pinned: [Project]
        public var groups: [(group: ProjectGroup, projects: [Project])]
        public var ungrouped: [Project]

        public static func == (a: Sections, b: Sections) -> Bool {
            a.pinned == b.pinned && a.ungrouped == b.ungrouped
                && a.groups.map(\.group) == b.groups.map(\.group)
                && a.groups.map(\.projects) == b.groups.map(\.projects)
        }
    }

    public var sections: Sections {
        let pinned = projects.filter(\.pinned)
        let rest = projects.filter { !$0.pinned }
        let groupIDs = Set(groups.map(\.id))
        return Sections(
            pinned: pinned,
            groups: groups.map { g in (g, rest.filter { $0.groupID == g.id }) },
            ungrouped: rest.filter { $0.groupID.map { !groupIDs.contains($0) } ?? true }
        )
    }
}

/// Loads / saves `DeckData` atomically.
public struct DeckDataStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// `CLAUDEDECK_DATA_DIR` points it elsewhere (demo mode, see tools/demo.sh).
    public static func `default`() -> DeckDataStore {
        if let dir = ProcessInfo.processInfo.environment["CLAUDEDECK_DATA_DIR"], !dir.isEmpty {
            return DeckDataStore(url: URL(fileURLWithPath: dir).appending(path: "deck.json"))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return DeckDataStore(url: base.appending(path: "ClaudeDeck/deck.json"))
    }

    public func load() -> DeckData {
        guard let data = try? Data(contentsOf: url) else { return DeckData() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let decoded = try? decoder.decode(DeckData.self, from: data) { return decoded }
        // Keep the unreadable file instead of silently overwriting the user's data.
        let broken = url.deletingPathExtension().appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: url, to: broken)
        return DeckData()
    }

    public func save(_ deck: DeckData) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(deck).write(to: url, options: .atomic)
    }
}
