import AppKit
import ClaudeDeckCore
import Foundation
import Network
import Observation
import os
import SystemConfiguration

private let peerLog = Logger(subsystem: "co.codemagnet.ClaudeDeck", category: "remote")

/// Remote mode (RemoteProtocol.swift). Host side: listens on Tailscale, sends the sessions'
/// state and answers permission prompts with the same keystrokes as the local buttons. Remote
/// side: connects to the paired Mac, shows its sessions in the sidebar and notifies.
///
/// Pairing records go to iCloud Drive (`ClaudeDeck/Remote/<host id>.json`); a
/// `claudedeck://pair?…` link (QR code / copy) is the fallback. Demo mode uses only
/// `CLAUDEDECK_PAIRING_DIR` and never iCloud.
@MainActor
@Observable
final class RemoteController {
    // MARK: Host state
    private(set) var hostState: RemoteServer.State = .stopped
    /// Names of the connected remotes.
    private(set) var connectedRemotes: [String] = []
    /// Addresses remotes are told to use (MagicDNS first); empty while Tailscale isn't up.
    private(set) var hostAddresses: [String] = []
    /// What the Mac found (Tailscale, then this network), before Settings' own order.
    private(set) var foundAddresses: [String] = []
    private(set) var hostError: String?
    /// Last answer a remote sent (diagnostics, DebugSnapshot).
    @ObservationIgnored private(set) var lastRemoteAnswer: String?
    /// Files coming in from remotes (uploads), a piece at a time.
    @ObservationIgnored private let receiver = RemoteTransfer.Receiver()
    var lastRejectedPeer: String? { server?.lastRejectedPeer }
    /// macOS Local Network access is off for ClaudeDeck (browsing is refused with
    /// kDNSServiceErr_PolicyDenied): devices on this network connect, but the listener never
    /// gets their connections. Checked while hosting on the local network.
    private(set) var localNetworkDenied = false
    @ObservationIgnored private var lanPermissionProbe: RemoteDiscovery?

    // MARK: Remote state
    enum Connection: Equatable {
        case off
        case noHost
        case connecting
        case connected
        case retrying(String, at: Date)
        case refused(String)
    }
    private(set) var connection: Connection = .off
    private(set) var snapshot: RemoteSnapshot?
    /// Hosts found in the pairing folder (excluding this Mac).
    private(set) var availableHosts: [RemotePairing] = []
    /// Online Macs in the tailnet (password mode tries each).
    private(set) var discoveredMacs: [String] = []
    /// The address the current connection uses (diagnostics).
    var connectedVia: String? { hostConnection?.connectedAddress }
    /// Hosts advertising on the local network (Bonjour), this Mac excluded.
    private(set) var lanHosts: [DiscoveredHost] = []
    @ObservationIgnored private var lanDiscovery: RemoteDiscovery?
    /// Prompts answered from here, waiting for the host's result.
    private(set) var answering: Set<UUID> = []
    /// Last failed answer (the prompt changed on the host meanwhile).
    private(set) var answerError: String?

    private(set) var local: RemoteLocalState

    // MARK: Live terminals
    enum TerminalState: Equatable { case waiting, live, ended }
    /// Remote side: state of each open remote terminal tab.
    private(set) var terminalStates: [UUID: TerminalState] = [:]
    /// Remote side: last known names of the other Mac's sessions (tab titles while disconnected).
    private(set) var terminalNames: [UUID: String] = [:]
    @ObservationIgnored private var sinks: [UUID: RemoteTerminalSink] = [:]
    /// Host side: sessions some remote watches, their unsent output, pending resizes.
    @ObservationIgnored private var watched: Set<UUID> = []
    @ObservationIgnored private var outputBuffers: [UUID: Data] = [:]
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var resizeTasks: [UUID: Task<Void, Never>] = [:]
    /// Host side: terminals sized by a remote viewer.
    @ObservationIgnored private var fitted: Set<UUID> = []
    /// Held while a remote watches a terminal: App Nap would otherwise delay the output timer by
    /// seconds when ClaudeDeck is in the background. Doesn't keep the Mac awake.
    @ObservationIgnored private var streamingActivity: NSObjectProtocol?
    /// Held while the server is up: App Nap would otherwise slow a hidden ClaudeDeck (display
    /// asleep, window covered) until a phone's connection or replies lag. The Mac can still sleep.
    @ObservationIgnored private var hostingActivity: NSObjectProtocol?
    /// Last push result (Settings).
    private(set) var pushStatus: String?
    @ObservationIgnored private var apnsToken: (value: String, issuedAt: Date)?
    /// Byte / event counters (DebugSnapshot's remote.txt).
    @ObservationIgnored private(set) var counters: [String: Int] = [:]

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var server: RemoteServer?
    @ObservationIgnored private var hostConnection: RemoteHostConnection?
    @ObservationIgnored private var connectedPairing: RemotePairing?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: TimeInterval = 2
    @ObservationIgnored private var folderWatcher: DirectoryWatcher?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var snapshotTimer: Timer?
    @ObservationIgnored private var addressTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private let localURL: URL
    /// Called with sessions that newly need the user (notifications).
    @ObservationIgnored var onAttention: ((RemoteSession, String) -> Void)?
    /// Called with sessions that no longer need the user (answered, seen): drop their notifications.
    @ObservationIgnored var onAttentionCleared: (([UUID]) -> Void)?

    private static let env = ProcessInfo.processInfo.environment
    /// Demo testing: two demo copies talk over 127.0.0.1.
    private static let allowLoopback = env["CLAUDEDECK_REMOTE_ALLOW_LOOPBACK"] != nil
    static let port: UInt16 = RemotePairing.listenPort(environment: env)
    /// Port of a host found with the password (demo testing: the other copy's port).
    static let connectPort: UInt16 = env["CLAUDEDECK_REMOTE_CONNECT_PORT"].flatMap(UInt16.init) ?? RemotePairing.defaultPort
    /// Id of the host found through Tailscale with the password (one at a time).
    static let passwordHostID = UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE")!

    static let pairingFolder: URL? = {
        if let dir = env["CLAUDEDECK_PAIRING_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir) }
        return AppModel.isDemo ? nil : RemotePairingFolder.defaultFolder()
    }()

    /// The computer name from System Settings › General › Sharing (not the Bonjour name, which
    /// gets a " (2)" suffix after a name clash on the network).
    static var hostName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }

    /// The host key, password key and APNs key at rest (remote.json keeps the rest). Demo copies
    /// keep theirs in a file next to their data, never in the Keychain.
    @ObservationIgnored private let secretStore: RemoteSecretStore
    @ObservationIgnored private var secretsRetry: Task<Void, Never>?

    init() {
        localURL = DeckDataStore.default().url.deletingLastPathComponent().appending(path: "remote.json")
        secretStore = AppModel.isDemo
            ? FileSecretStore(url: localURL.deletingLastPathComponent().appending(path: "remote-secrets.json"))
            : KeychainSecretStore(service: "co.codemagnet.ClaudeDeck.remote")
        local = RemoteLocalStore.load(from: localURL, secrets: secretStore)
        hostTransfers.send = { [weak self] message in self?.hostConnection?.send(message) ?? false }
        hostTransfers.onDownloaded = { file in RemoteController.saveToDownloads(file) }
        hostTransfers.onUploaded = { [weak self] projectID, folder, _ in self?.listHostDirectory(projectID, path: folder) }
    }

    /// A file from the other Mac: into Downloads (a free name), shown in the Finder.
    static func saveToDownloads(_ file: URL) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        let name = RemoteTransfer.freeName(file.lastPathComponent, in: downloads)
        let target = downloads.appending(path: name)
        do {
            try FileManager.default.moveItem(at: file, to: target)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    func start(model: AppModel) {
        self.model = model
        Self.current = self
        let previous = model.onCountsChanged
        model.onCountsChanged = { [weak self] in
            previous?()
            self?.publishSnapshot()
        }
        // A note came, was answered or went: the snapshot says so, and a phone with that
        // conversation open fetches the page with the notes at once.
        model.onAgentNotesChanged = { [weak self] in self?.publishSnapshot() }
        // Antigravity's quota was read: the phones' quota row.
        model.antigravityUsage.onChange = { [weak self] in self?.publishSnapshot() }
        model.codexUsage.onChange = { [weak self] in self?.publishSnapshot() }
        // A decision asked or answered: the phones' lists; a new one is also pushed.
        let previousDecisions = model.onDecisionsChanged
        model.onDecisionsChanged = { [weak self] added in
            previousDecisions?(added)
            self?.publishSnapshot()
            if let added { self?.pushDecision(added) }
        }
        // The Owner Inbox changed (a post, a reply, an answer, done, read): the phones'
        // timeline at once; a needs-action post or question is also pushed.
        let previousInbox = model.onInboxChanged
        model.onInboxChanged = { [weak self] added in
            previousInbox?(added)
            self?.publishSnapshot()
            if let added { self?.pushInbox(added) }
        }
        // A Portfolio card or wait changed, or an item crossed the reminder threshold.
        let previousPortfolio = model.onPortfolioChanged
        model.onPortfolioChanged = { [weak self] in
            previousPortfolio?()
            self?.publishSnapshot()
        }
        // An approval asked or answered: the phones' list.
        // A new one is also pushed (phones that aren't looking); a result line updates the history.
        model.approvals.observe { [weak self] change in
            self?.publishSnapshot()
            if case .added(let approval) = change {
                self?.pushNotice(title: approval.isPurchase ? String(localized: "Purchase waiting for your approval") : String(localized: "Approval needed"),
                                 body: approval.title, collapseID: "approval-\(approval.id)", threadID: "approvals")
            }
        }
        let previousAgenda = AgendaController.shared.onChange
        AgendaController.shared.onChange = { [weak self] in
            previousAgenda?()
            self?.publishSnapshot()
        }
        let previousSaved = model.onSaved
        model.onSaved = { [weak self] in
            previousSaved?()
            self?.publishSnapshot()
        }
        let previousAttention = model.onAttention
        model.onAttention = { [weak self] event in
            previousAttention?(event)
            self?.push(event)
        }
        let previousTranscript = model.onTranscriptChanged
        model.onTranscriptChanged = { [weak self] id in
            previousTranscript?(id)
            self?.transcriptChanged(id)
        }
        model.terminals.onOutput = { [weak self] id, bytes in self?.terminalOutput(id, bytes) }
        model.terminals.onResize = { [weak self] id in self?.terminalResized(id) }
        let previousExit = model.terminals.onExit
        model.terminals.onExit = { [weak self] id, code in
            previousExit?(id, code)
            self?.terminalExited(id)
        }
        if let folder = Self.pairingFolder {
            let watcher = DirectoryWatcher(url: folder, debounce: 0.5) { [weak self] in
                Task { @MainActor in self?.pairingFolderChanged() }
            }
            watcher.start()
            folderWatcher = watcher
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        refresh()
    }

    func stop() {
        server?.stop()
        server = nil
        hostConnection?.close()
        hostConnection = nil
        retryTask?.cancel()
        snapshotTimer?.invalidate()
    }

    /// Matches both sides to the settings.
    func refresh() {
        guard let settings = model?.deck.settings else { return }
        retryUnreadSecrets()
        // Local-network access changes what the listener accepts and advertises: start it over.
        if server != nil, hostingLAN != settings.remoteLAN { restartServer() }
        settings.remoteHost ? startHosting() : stopHosting()
        updateLANPermissionProbe(settings.remoteHost && settings.remoteLAN)
        updateLANDiscovery(settings.remoteClient)
        settings.remoteClient ? reconnect(force: false) : disconnect()
    }

    private func saveLocal() {
        try? RemoteLocalStore.save(&local, to: localURL, secrets: secretStore)
    }

    /// Keys the Keychain didn't give back (locked, access denied): asked for again after 30 s,
    /// then less and less often (up to every 10 min: a denied access prompt mustn't come back
    /// every 30 s). Meanwhile nothing replaces them, and this Mac doesn't host without its key.
    private func retryUnreadSecrets() {
        guard !local.unreadSecrets.isEmpty, secretsRetry == nil else { return }
        secretsRetry = Task { @MainActor [weak self] in
            var delay: TimeInterval = 30
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 600)
                guard let self else { return }
                if RemoteLocalStore.readSecrets(&self.local, secrets: self.secretStore) {
                    self.apnsToken = nil
                    self.refresh()
                    self.refreshAddresses()
                }
                if self.local.unreadSecrets.isEmpty { break }
            }
            self?.secretsRetry = nil
        }
    }

    private static let keychainKeyError = String(localized: "The pairing key couldn't be read from the Keychain. ClaudeDeck keeps trying; New Key replaces it (paired devices then pair again).")

    // MARK: Host

    /// Whether the running listener accepts the local network (and advertises over Bonjour).
    @ObservationIgnored private var hostingLAN = false

    /// Terminals sized by a remote viewer get the window's size back.
    private func releaseFitted() {
        for id in fitted { model?.terminals.view(for: id)?.forcedGrid = nil }
        fitted = []
    }

    private func restartServer() {
        releaseFitted()
        watched = []
        updateStreamingActivity()
        endHostingActivity()
        outputBuffers = [:]
        server?.stop()
        server = nil
        snapshotTimer?.invalidate()
        snapshotTimer = nil
        connectedRemotes = []
    }

    private func startHosting() {
        // Without its key (still in a locked Keychain) this Mac doesn't listen: a phone then
        // retries as if the Mac were away, instead of being refused and stopping.
        guard local.hasHostKey else {
            hostError = Self.keychainKeyError
            return
        }
        if hostingActivity == nil {
            hostingActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Hosting sessions for paired devices")
        }
        if server == nil {
            let lan = model?.deck.settings.remoteLAN == true
            hostingLAN = lan
            let server = RemoteServer(port: Self.port, key: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.model?.deck.settings.remoteHost == true, self.local.hasHostKey else { return nil }
                    return self.local.hostKey
                }
            }, acceptsPeer: { ip in
                RemotePeerPolicy.acceptsSource(ip, lan: lan, loopback: Self.allowLoopback)
            })
            // A Tailscale address must also have arrived on the Mac's Tailscale interface.
            server.acceptsPath = { ip, localIP in
                let decision = RemotePeerPolicy.decide(remoteIP: ip, localIP: localIP, interfaces: Tailscale.allInterfaceAddresses(),
                                                       lan: lan, loopback: Self.allowLoopback)
                if decision.fellBack {
                    peerLog.notice("Couldn't tell where \(ip, privacy: .public) arrived (local \(localIP ?? "unknown", privacy: .public)); accepted by its address")
                }
                return decision.accept
            }
            if lan { server.bonjour = (Self.hostName, local.hostID) }
            server.onStateChange = { [weak self] state in
                MainActor.assumeIsolated { self?.hostState = state }
            }
            server.onPeersChanged = { [weak self] names in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let arrived = !names.isEmpty && names != self.connectedRemotes
                    self.connectedRemotes = names
                    RemotePhoneFeeds.shared.setConnected(!names.isEmpty, model: self.model) { [weak self] in self?.publishSnapshot() }
                    // The idle tick may have skipped a while: a phone that comes in gets the present.
                    if arrived { self.publishSnapshot() }
                }
            }
            server.onAnswerDecision = { [weak self] id, answer in
                MainActor.assumeIsolated { self?.model?.answerDecision(id, answer: answer, from: "phone") }
            }
            server.onDismissDecision = { [weak self] id in
                MainActor.assumeIsolated { self?.model?.dismissDecision(id, from: "phone") }
            }
            server.onAnswerApproval = { [weak self] id, approve in
                MainActor.assumeIsolated { _ = self?.model?.answerApproval(id, approve: approve, from: "phone") }
            }
            server.onReapproveApproval = { [weak self] id in
                MainActor.assumeIsolated { _ = self?.model?.reapproveApproval(id, from: "phone") }
            }
            server.onChangeDecisionAnswer = { [weak self] id, answer in
                MainActor.assumeIsolated { self?.model?.changeDecisionAnswer(id, answer: answer, from: "phone") }
            }
            server.onInboxPage = { [weak self] before, limit, reply in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { reply(RemoteInboxPage(messages: [])); return }
                    reply(RemoteInbox.page(model.inbox, before: before, limit: limit))
                }
            }
            server.onInboxGet = { [weak self] id, reply in
                MainActor.assumeIsolated { reply(self?.model?.inbox.message(id).map { RemoteInbox.whole($0) }) }
            }
            server.onInboxReply = { [weak self] id, text, reply in
                MainActor.assumeIsolated {
                    // Not `?? error`: nil from phoneInboxReply means it went.
                    guard let model = self?.model else { reply(String(localized: "The reply couldn't be sent.")); return }
                    reply(model.phoneInboxReply(id, text: text))
                }
            }
            server.onInboxCompose = { [weak self] sessionID, text, reply in
                MainActor.assumeIsolated {
                    let result = self?.model?.phoneInboxCompose(to: sessionID, text: text) ?? (nil, String(localized: "The reply couldn't be sent."))
                    reply(result.0, result.1)
                }
            }
            server.onInboxDone = { [weak self] id, done in
                MainActor.assumeIsolated { _ = self?.model?.setInboxDone(id, done, by: "phone") }
            }
            server.onInboxSeen = { [weak self] until in
                // Never past this Mac's clock: a phone running ahead mustn't mark later posts read.
                MainActor.assumeIsolated { self?.model?.inboxSeen(until: min(until, Date())) }
            }
            server.onInboxMirror = { [weak self] sessionID, on in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.session(sessionID)?.kind == .claude else { return }
                    model.setInboxMirror(sessionID, on, by: "phone")
                }
            }
            server.onPortfolioNote = { [weak self] projectID, text in
                MainActor.assumeIsolated { self?.model?.setPortfolioNotes(projectID, text: text, by: "phone") }
            }
            server.onPortfolioWaitDone = { [weak self] id, done in
                MainActor.assumeIsolated { _ = self?.model?.setPortfolioWaitDone(id, done, by: "phone") }
            }
            server.onServerPlanRepair = { deploymentID, reply in
                MainActor.assumeIsolated { ServerPlanController.shared.fixWithClaude(deploymentID) { reply($0, $1) } }
            }
            server.onDismissServerIssues = { ids, all in
                MainActor.assumeIsolated { ServerPlanController.shared.clearFromPhone(deploymentIDs: ids, all: all) }
            }
            server.onServerPlanContainers = { serverID, logsOf, reply in
                MainActor.assumeIsolated {
                    _ = Task { @MainActor in reply(await ServerPlanController.shared.phoneContainers(serverID: serverID, logsOf: logsOf)) }
                }
            }
            server.onServerPlanContainerAction = { serverID, container, verb, reply in
                MainActor.assumeIsolated {
                    _ = Task { @MainActor in reply(await ServerPlanController.shared.phoneContainerAction(serverID: serverID, container: container, verb: verb)) }
                }
            }
            server.onPermission = { [weak self] id, stamp, approve in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return false }
                    let at = Date(timeIntervalSince1970: stamp)
                    let applied = approve ? model.approvePermission(id, expectedAt: at) : model.denyPermission(id, expectedAt: at)
                    self?.lastRemoteAnswer = "\(approve ? "allow" : "deny") \(id.uuidString): \(applied ? "sent" : "stale")"
                    if applied { self?.publishSnapshot() }
                    return applied
                }
            }
            server.onAnswerQuestion = { [weak self] id, toolUseID, answers, reply in
                MainActor.assumeIsolated {
                    guard let self else { reply(false); return }
                    self.answerQuestion(id, toolUseID: toolUseID, answers: answers, reply: reply)
                }
            }
            server.onTerminalOpen = { [weak self] id in
                MainActor.assumeIsolated { self?.terminalStart(id) }
            }
            server.onTerminalInput = { [weak self] id, data in
                MainActor.assumeIsolated {
                    self?.counters["inputReceived", default: 0] += data.count
                    // The same path as a key press on this Mac (status follows, e.g. "1" answers a prompt).
                    guard let self, let terminals = self.model?.terminals else { return }
                    // A read-only helper session (adopted from an older helper) or a terminal whose
                    // program ended takes no keys: say so on the phone instead of dropping them silently.
                    if terminals.readOnlySessions.contains(id) {
                        self.noticeDroppedInput(id, readOnly: true)
                        return
                    }
                    guard let view = terminals.view(for: id), terminals.isRunning(id) else {
                        self.noticeDroppedInput(id, readOnly: false)
                        return
                    }
                    view.send(source: view, data: ArraySlice(data))
                }
            }
            server.onHistoryRequest = { [weak self] id, before, after, limit, reply in
                MainActor.assumeIsolated { self?.history(id, before: before, after: after, limit: limit, reply: reply) }
            }
            server.onEditsRequest = { [weak self] id, after, reply in
                MainActor.assumeIsolated { self?.edits(id, after: after, reply: reply) }
            }
            server.onNetDiffRequest = { [weak self] id, path, reply in
                MainActor.assumeIsolated { self?.netDiff(id, path: path, reply: reply) }
            }
            server.onStartSession = { [weak self] projectID, prompt in
                MainActor.assumeIsolated { self?.startSession(in: projectID, prompt: prompt) }
            }
            server.onStartShell = { [weak self] projectID, command in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.project(projectID) != nil else { return nil }
                    let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let id = trimmed.isEmpty ? model.newShell(in: projectID) : model.newCommandShell(in: projectID, command: trimmed)
                    self?.publishSnapshot()
                    return id
                }
            }
            server.onStartAgent = { [weak self] projectID, agentID, prompt in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.project(projectID) != nil,
                          case .success(let agent?) = TerminalAgent.parse(agentID), model.agentAvailable(agent) else { return nil }
                    let id = model.newAgentSession(in: projectID, agent: agent, prompt: prompt, select: false)
                    self?.publishSnapshot()
                    return id
                }
            }
            server.onPastConversations = { [weak self] projectID, reply in
                MainActor.assumeIsolated {
                    guard let path = self?.model?.deck.project(projectID)?.path else { reply([]); return }
                    Task.detached {
                        reply(TranscriptIndex.sessions(forProject: path, limit: 40).map {
                            RemotePastConversation(id: $0.id, title: $0.title, modifiedAt: $0.modifiedAt)
                        })
                    }
                }
            }
            server.onResumeConversation = { [weak self] projectID, conversationID in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.project(projectID) != nil,
                          conversationID.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
                    let id = model.newSession(in: projectID, resumeID: conversationID)
                    self?.publishSnapshot()
                    return id
                }
            }
            server.onInterrupt = { [weak self] id in
                MainActor.assumeIsolated {
                    // Only while working: on a prompt, Esc means Deny (the phone has a button for that).
                    guard let model = self?.model, model.terminals.isRunning(id), model.status(of: id).display.isRunning else { return }
                    model.terminals.type("\u{1b}", into: id)
                }
            }
            server.onFileRequest = { [weak self] request, reply in
                MainActor.assumeIsolated {
                    switch request {
                    case .listDirectory(let projectID, let path):
                        guard let root = self?.fileRoot(projectID) else { return }
                        Task.detached {
                            let result = RemoteFiles.list(path, in: root)
                            reply(.directory(projectID: projectID, path: path, entries: result.entries, error: result.error))
                        }
                    case .readFile(let projectID, let path):
                        guard let root = self?.fileRoot(projectID) else { return }
                        Task.detached {
                            let result = RemoteFiles.read(path, in: root)
                            reply(.file(projectID: projectID, path: path, text: result.text, size: result.size, error: result.error))
                        }
                    case .downloadFile(let projectID, let path, let offset):
                        guard let root = self?.fileRoot(projectID) else { return }
                        Task.detached {
                            let piece = RemoteTransfer.read(path, in: root, offset: offset)
                            reply(.fileChunk(projectID: projectID, path: path, offset: offset, total: piece.total, data: piece.data, error: piece.error))
                        }
                    case .uploadFile(let projectID, let folder, let name, let offset, let total, let data):
                        guard let self, let root = self.fileRoot(projectID) else { return }
                        let receiver = self.receiver
                        Task.detached {
                            let result = receiver.receive(root: root, folder: folder, name: name, offset: offset, total: total, data: data)
                            reply(.uploadAck(projectID: projectID, folder: folder, name: name, received: result.received, path: result.path, error: result.error))
                        }
                    default:
                        break
                    }
                }
            }
            server.onStopSession = { [weak self] id in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.terminals.isRunning(id) else { return }
                    model.stop(id)
                }
            }
            server.onResumeSession = { [weak self] id in
                MainActor.assumeIsolated {
                    guard let model = self?.model, let session = model.deck.session(id), !model.terminals.isRunning(id) else { return }
                    // A stopped terminal starts again like the Mac's Reopen: its folder, its command
                    // (an agent terminal continues its last conversation).
                    model.launch(id, resume: session.terminalAgent != nil || (session.kind == .claude && model.canResume(id)))
                    self?.publishSnapshot()
                }
            }
            server.onTerminalFit = { [weak self] id, cols, rows in
                MainActor.assumeIsolated {
                    guard let view = self?.model?.terminals.view(for: id) else { return }
                    view.forcedGrid = cols == 0 ? nil : (cols, rows)
                    if cols == 0 { self?.fitted.remove(id) } else { self?.fitted.insert(id) }
                }
            }
            server.onMarkSeen = { [weak self] id in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.session(id) != nil else { return }
                    model.markSeen(id)
                    self?.publishSnapshot()
                }
            }
            server.onSendPrompt = { [weak self] id, text in
                MainActor.assumeIsolated { self?.sendPrompt(id, text: text) }
            }
            server.onQueuePrompt = { [weak self] id, text in
                MainActor.assumeIsolated {
                    self?.model?.enqueue(id, text: text)
                    self?.publishSnapshot()
                }
            }
            server.onAskAgents = { [weak self] id, agents, request in
                MainActor.assumeIsolated { self?.model?.askAgents(agents, about: id, request: request) }
            }
            server.onAgentNoteAction = { [weak self] id, note, action in
                MainActor.assumeIsolated { self?.model?.agentNoteAction(note, in: id, action: action) }
            }
            server.onAgentDetails = { [weak self] reply in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    reply(model.remoteAgentDetails())
                }
            }
            server.onInput = { events, reply in
                RemoteInputInjector.shared.apply(events, reply: reply)
            }
            server.onSettings = { [weak self] change, reply in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    let catalog = RemoteSettingsCatalog(model: model)
                    guard let change else { return reply(catalog.form(), nil) }
                    let error = catalog.apply(key: change.key, value: change.value)
                    // A moment later, so what the change started (the agent API listening, a
                    // sync) shows in the answer; the phone already shows the new value.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        reply(catalog.form(), error)
                    }
                }
            }
            server.onAgentRegistration = { [weak self] id, approve, url, authHeader in
                MainActor.assumeIsolated {
                    if approve { self?.model?.approveAgent(id, url: url ?? "", authHeader: authHeader ?? "") } else { self?.model?.rejectAgent(id) }
                }
            }
            server.onQueueAction = { [weak self] id, prompt, action in
                MainActor.assumeIsolated {
                    self?.model?.queueAction(id, prompt: prompt, action: action)
                    self?.publishSnapshot()
                }
            }
            server.onSendPromptWithFiles = { [weak self] id, text, files, reply in
                MainActor.assumeIsolated {
                    guard let self else { reply(String(localized: "ClaudeDeck isn't ready.")); return }
                    reply(self.sendPrompt(id, text: text, files: files))
                }
            }
            server.onPermissionMode = { [weak self] id, cycle, reply in
                MainActor.assumeIsolated {
                    guard let self else { reply(nil); return }
                    self.permissionMode(id, cycle: cycle, reply: reply)
                }
            }
            server.onBrowseFolder = { path, reply in
                // Off the main thread: a slow disk shouldn't stall the app.
                DispatchQueue.global(qos: .userInitiated).async {
                    let home = FileManager.default.homeDirectoryForCurrentUser.path
                    let resolved = path.isEmpty ? home : (path as NSString).expandingTildeInPath
                    do {
                        let names = try FileManager.default.contentsOfDirectory(atPath: resolved).filter { name in
                            var isDirectory: ObjCBool = false
                            return !name.hasPrefix(".")
                                && FileManager.default.fileExists(atPath: (resolved as NSString).appendingPathComponent(name), isDirectory: &isDirectory)
                                && isDirectory.boolValue
                        }
                        reply(.folder(requested: path, path: resolved, folders: names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, error: nil))
                    } catch {
                        reply(.folder(requested: path, path: resolved, folders: [], error: error.localizedDescription))
                    }
                }
            }
            server.onAddProject = { [weak self] path in
                MainActor.assumeIsolated {
                    var isDirectory: ObjCBool = false
                    guard let self, let model = self.model, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                          !model.deck.projects.contains(where: { $0.path == path }) else { return }
                    model.addProject(path: path)
                    self.publishSnapshot()
                }
            }
            server.onSessionAction = { [weak self] id, action in
                MainActor.assumeIsolated {
                    guard let model = self?.model, let session = model.deck.session(id) else { return }
                    switch action {
                    case .rename(let name):
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { model.renameSession(id, to: String(trimmed.prefix(200))) }
                    case .restart:
                        // From the phone the owner already chose it there: no dialog on the Mac (one
                        // nobody at the Mac would answer). A stopped session simply starts again.
                        if model.terminals.isRunning(id) {
                            if model.canRestart(id) { Task { await model.restartSession(id, busy: .force, interactive: false) } }
                        } else {
                            model.launch(id, resume: session.kind == .claude && model.canResume(id))
                        }
                    case .close:
                        if model.terminals.isRunning(id) { model.stop(id) }
                    case .startFresh:
                        if !model.terminals.isRunning(id) { model.launch(id, resume: false) }
                    case .remove:
                        model.removeSession(session.id)
                    case .insert(let text):
                        model.terminals.paste(text, into: id)
                    case .remoteControlOff:
                        // The owner asked on the phone: typed once the turn is over (logged).
                        model.turnOffRemoteControl([id], by: String(localized: "Phone"))
                    }
                    self?.publishSnapshot()
                }
            }
            server.onProjectAction = { [weak self] id, action, reply in
                MainActor.assumeIsolated {
                    guard let model = self?.model, model.deck.project(id) != nil else { return }
                    switch action {
                    case .pin(let pinned):
                        model.mutate { $0.updateProject(id) { $0.pinned = pinned } }
                    case .rename(let name):
                        model.renameProject(id, to: name, folder: false)
                    case .renameFolder(let name):
                        reply(model.renameProject(id, to: name, folder: true))
                    }
                    self?.publishSnapshot()
                }
            }
            server.onPasteFiles = { [weak self] id, files, reply in
                MainActor.assumeIsolated {
                    guard let self else { reply(String(localized: "ClaudeDeck isn't ready.")); return }
                    reply(self.pasteFiles(id, files: files))
                }
            }
            server.onRegisterPush = { [weak self] device in
                MainActor.assumeIsolated { self?.registerPush(device) }
            }
            server.onWatchedChanged = { [weak self] sessions in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watched = sessions
                    self.outputBuffers = self.outputBuffers.filter { sessions.contains($0.key) }
                    // Nobody watches any more: the window gets its size back.
                    for id in self.fitted where !sessions.contains(id) {
                        self.model?.terminals.view(for: id)?.forcedGrid = nil
                        self.fitted.remove(id)
                    }
                    self.updateStreamingActivity()
                }
            }
            self.server = server
            server.start()
            // Names, details and times change without a count change; resend when they do.
            snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.snapshotTick() }
            }
        }
        publishSnapshot()
        refreshAddresses()
    }

    private func stopHosting() {
        guard server != nil || !hostAddresses.isEmpty else { return }
        releaseFitted()
        watched = []
        updateStreamingActivity()
        endHostingActivity()
        outputBuffers = [:]
        server?.stop()
        server = nil
        snapshotTimer?.invalidate()
        snapshotTimer = nil
        hostState = .stopped
        connectedRemotes = []
        RemotePhoneFeeds.shared.setConnected(false, model: nil) {}
        if let folder = Self.pairingFolder { RemotePairingFolder.remove(local.hostID, in: folder) }
    }

    /// Looks up the Tailscale name and IPs (off the main thread) and republishes the pairing.
    func refreshAddresses() {
        guard model?.deck.settings.remoteHost == true else { return }
        addressTask?.cancel()
        let lan = model?.deck.settings.remoteLAN == true
        addressTask = Task { @MainActor [weak self] in
            let found = await Task.detached { () -> (tailscale: [String], lan: [String]) in
                let status = Tailscale.status()
                var addresses: [String] = []
                if let dns = status?.dnsName { addresses.append(dns) }
                for ip in (status?.ips ?? []) + Tailscale.interfaceAddresses() where !addresses.contains(ip) {
                    addresses.append(ip)
                }
                // Local network on: its IPs too, after Tailscale's (remotes try them in order;
                // at home Bonjour usually finds the Mac first).
                return (addresses, lan ? Tailscale.lanAddresses() : [])
            }.value
            guard let self, !Task.isCancelled else { return }
            self.foundAddresses = found.tailscale + found.lan
            self.applyAddressOrder()
            self.hostError = !self.local.hasHostKey ? Self.keychainKeyError
                : found.tailscale.isEmpty && found.lan.isEmpty
                ? String(localized: "Tailscale isn't running on this Mac. Install it and sign in, then try again.")
                : nil
        }
    }

    /// The order set in Settings › Remote › Addresses, ahead of the found addresses; republished
    /// to paired devices (snapshot and pairing code).
    func applyAddressOrder() {
        // Addresses typed in Settings that are no longer this Mac's go behind the live ones.
        let current = Set(Tailscale.allInterfaceAddresses().map(\.ip))
        let ordered = RemoteHostConnection.publishedOrder(custom: model?.deck.settings.remoteAddresses ?? [], found: foundAddresses, current: current)
        hostAddresses = Self.allowLoopback ? ordered + ["127.0.0.1"] : ordered
        publishPairing()
        publishSnapshot()
    }

    var hostPairing: RemotePairing? {
        guard !hostAddresses.isEmpty, local.hasHostKey else { return nil }
        return RemotePairing(id: local.hostID, hostName: Self.hostName, addresses: hostAddresses, port: Self.port, key: local.hostKey, updatedAt: Date())
    }

    private func publishPairing() {
        guard let folder = Self.pairingFolder, let pairing = hostPairing else { return }
        do {
            try RemotePairingFolder.write(pairing, in: folder)
        } catch {
            hostError = String(localized: "Couldn't write the pairing to iCloud Drive: \(error.localizedDescription)")
        }
    }

    /// The same password on both Macs: it becomes this Mac's host key and the key used to find
    /// and open the other Mac. No iCloud Drive needed.
    var hasPassword: Bool { local.hostUsesPassword || local.passwordKey != nil }

    func setPassword(_ password: String) {
        let key = RemoteHandshake.key(fromPassword: password)
        let changed = key != local.hostKey
        local.hostKey = key
        local.hostUsesPassword = true
        local.passwordKey = key
        saveLocal()
        if changed { server?.disconnectAll(reason: String(localized: "The pairing key changed on the other Mac.")) }
        publishPairing()
        // Not hosting for want of a key until now.
        if server == nil { refresh() }
        reconnect(force: true)
    }

    func removePassword() {
        local.passwordKey = nil
        local.lastHostAddress = nil
        regenerateHostKey()
        reconnect(force: true)
    }

    /// New key: every paired remote has to pair again (iCloud Drive does it on its own).
    func regenerateHostKey() {
        local.hostKey = RemotePairing.makeKey()
        local.hostUsesPassword = false
        saveLocal()
        server?.disconnectAll(reason: String(localized: "The pairing key changed on the other Mac."))
        publishPairing()
        if server == nil { refresh() }
    }

    /// When the idle timer last rebuilt the snapshot with no phone connected.
    @ObservationIgnored private var idleSnapshotAt = Date.distantPast

    /// The 2 s timer. Building the snapshot walks every session (a few percent of the main thread
    /// with forty of them), so with no phone connected it runs every 30 s only; a phone that
    /// connects gets a fresh one at once (onPeersChanged).
    private func snapshotTick() {
        if connectedRemotes.isEmpty {
            guard Date().timeIntervalSince(idleSnapshotAt) >= 30 else { return }
            idleSnapshotAt = Date()
        }
        publishSnapshot()
    }

    private func publishSnapshot() {
        guard let server, let model else { return }
        var snapshot = Self.makeSnapshot(model)
        // How to reach this Mac away from home (a phone paired on the local network learns it here).
        snapshot.hostID = local.hostID
        snapshot.features = RemoteSnapshot.Feature.all
        snapshot.agents = model.agents.map { RemoteAgent(id: $0.id, name: $0.name) }
        snapshot.pendingAgents = model.pendingAgents.map { RemotePendingAgent(id: $0.id, name: $0.name, host: $0.host, description: $0.description, needs: $0.needs) }
        // Pinned first, like the sidebar.
        snapshot.projects = (model.deck.projects.filter(\.pinned) + model.deck.projects.filter { !$0.pinned })
            .map { RemoteProject(id: $0.id, name: $0.name, pinned: $0.pinned, path: $0.path, status: $0.status) }
        // The account new sessions start on (not always the default one).
        if case .ok(let usage) = model.shownUsageMonitor.state {
            snapshot.usage = RemoteUsage(fiveHour: usage.fiveHour?.usedPercent, fiveHourResetsAt: usage.fiveHour?.resetsAt,
                                         week: usage.sevenDay?.usedPercent, weekResetsAt: usage.sevenDay?.resetsAt,
                                         account: model.hasOtherAccounts ? model.accountLabel(model.shownUsageAccount) : nil)
        }
        var agents: [RemoteTerminalAgent] = []
        if model.agentAvailable(.antigravity) {
            let quotas = model.shownAntigravityUsage?.groups.map { group -> RemoteTerminalAgent.Quota in
                let fiveHour = group.buckets.first { $0.window == "5h" }
                let week = group.buckets.first { $0.window == "weekly" }
                return RemoteTerminalAgent.Quota(name: group.shortName,
                                                 fiveHour: fiveHour?.usageWindow?.usedPercent, fiveHourResetsAt: fiveHour?.resetsAt,
                                                 week: week?.usageWindow?.usedPercent, weekResetsAt: week?.resetsAt)
            }
            agents.append(RemoteTerminalAgent(id: RemoteTerminalAgent.antigravity, name: TerminalAgent.antigravity.displayName, quotas: quotas))
        }
        if model.agentAvailable(.codex) {
            // One quota row: the short window as "5h", the long one (a week, 30 days) as "week".
            let quotas = model.shownCodexUsage.map { usage in
                [RemoteTerminalAgent.Quota(name: "GPT",
                                           fiveHour: usage.shortWindow?.usedPercent, fiveHourResetsAt: usage.shortWindow?.resetsAt,
                                           week: usage.longWindow?.usedPercent, weekResetsAt: usage.longWindow?.resetsAt)]
            }
            agents.append(RemoteTerminalAgent(id: RemoteTerminalAgent.codex, name: TerminalAgent.codex.displayName, quotas: quotas))
        }
        snapshot.terminalAgents = agents
        snapshot.addresses = hostAddresses.filter { $0 != "127.0.0.1" }
        snapshot.addressesOrdered = model.deck.settings.remoteAddresses.isEmpty ? nil : true
        snapshot.homePath = FileManager.default.homeDirectoryForCurrentUser.path
        snapshot.serverPlan = ServerPlanController.shared.remoteStatus
        snapshot.decisions = model.decisions.forRemote()
        snapshot.approvals = model.approvals.pending
        snapshot.approvalHistory = model.approvals.book.phoneHistory(now: Date())
        snapshot.decisionHistory = model.decisions.historyForRemote()
        snapshot.agendas = AgendaController.shared.remoteAgendas
        snapshot.agentsRunning = model.cliRunningStarted
        snapshot.agentsCap = model.deck.settings.maxStartedSessions
        snapshot.agentsQueued = model.deck.cliQueue.filter { $0.status == .queued }.count
        snapshot.load = LoadController.shared.remoteLoad
        snapshot.inbox = model.remoteInbox()
        snapshot.portfolio = model.remotePortfolio()
        RemotePhoneFeeds.shared.apply(to: &snapshot, model: model)
        server.snapshot = snapshot
    }

    private static func makeSnapshot(_ model: AppModel) -> RemoteSnapshot {
        // Sessions in an agent tree: they started a session, or a session started them.
        let starters = Set(model.deck.sessions.compactMap(\.startedBy))
        let multipleAccounts = !model.deck.settings.accounts.isEmpty
        let pendingDecisions = Dictionary(grouping: model.decisions.pending.compactMap(\.sessionID), by: { $0 }).mapValues(\.count)
        let queued = model.deck.cliQueue.filter { $0.status == .queued }
        let sessions: [RemoteSession] = model.deck.sessions.compactMap { session in
            let status = model.status(of: session.id)
            guard let state = RemoteSession.State(status.display) else { return nil }
            // Closed Claude sessions only when they can be resumed; stopped terminals always (the
            // remote lists both under "Closed" and starts a terminal again with its command).
            if state == .notStarted, session.kind == .claude, !model.canResume(session.id) { return nil }
            var remote = RemoteSession(
                id: session.id,
                name: session.name,
                project: model.deck.project(session.projectID)?.name ?? "",
                state: state,
                detail: status.detail.map { String($0.prefix(300)) },
                updatedAt: status.updatedAt,
                unseen: model.isUnseenIdle(session.id),
                permissionStamp: model.pendingPermissionStamp(session.id)?.timeIntervalSince1970
            )
            remote.kind = session.kind == .shell ? RemoteSession.terminalKind : RemoteSession.claudeKind
            remote.terminalAgent = session.terminalAgent?.rawValue
            remote.queue = session.queue.isEmpty ? nil : session.queue
            if !session.queue.isEmpty { remote.queueSendBlocker = model.queueSendBlocker(session.id) }
            remote.notesRevision = model.agentNotesRevision[session.id]
            if model.remoteControlOn.contains(session.id) { remote.remoteControl = true }
            if session.kind == .claude, session.startedBy != nil || starters.contains(session.id) {
                let options = session.launchOptions
                let state = model.cliState(session)
                let sims = model.simHolds.held(by: session.id).count
                let starts = queued.filter { $0.caller == session.id }.count
                remote.agent = RemoteAgentInfo(
                    startedBy: session.startedBy, model: options?.model, effort: options?.effort, permissionMode: options?.permissionMode,
                    account: multipleAccounts ? model.accountLabel(model.accountID(of: session)) : nil,
                    limitState: state == "limit_reached" || state == "switching_account" ? state : nil,
                    runningSince: model.runningSince(session.id),
                    simulators: sims > 0 ? sims : nil, pendingDecisions: pendingDecisions[session.id],
                    queuedStarts: starts > 0 ? starts : nil)
            }
            if let program = status.display.program {
                // "service" is new: older remotes don't know it and show a plain terminal.
                remote.program = RemoteProgramStatus(state: program.state.rawValue, exitCode: program.exitCode, kind: program.kind?.rawValue,
                                                     ports: program.state == .service ? program.ports : nil)
                // Older remotes only show "Terminal": the detail says what it's doing. Its first
                // " · " part is the label (newer remotes drop it), so a service's ports go in parentheses.
                let label = program.state == .service
                    ? TerminalService.portsLabel(program.ports).map { String(localized: "Server (\($0))") } ?? String(localized: "Server")
                    : StatusStyle.programLabel(program)
                remote.detail = ([label] + [status.detail].compactMap { $0 })
                    .joined(separator: " · ").prefix(300).description
            }
            return remote
        }
        return RemoteSnapshot(hostName: hostName, sessions: sessions)
    }

    // MARK: Host — live terminals

    private func endHostingActivity() {
        guard let activity = hostingActivity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        hostingActivity = nil
    }

    private func updateStreamingActivity() {
        if watched.isEmpty, let activity = streamingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            streamingActivity = nil
        } else if !watched.isEmpty, streamingActivity == nil {
            streamingActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Streaming a terminal to another Mac"
            )
        }
    }

    /// The folder a file request is about: a project's, or the home folder for `RemoteFiles.homeID`
    /// (the paired device can already open a shell here, so this exposes nothing new).
    private func fileRoot(_ projectID: UUID) -> String? {
        projectID == RemoteFiles.homeID ? FileManager.default.homeDirectoryForCurrentUser.path : model?.deck.project(projectID)?.path
    }

    private func terminalStart(_ id: UUID) -> RemoteServer.TerminalStart? {
        guard let model, model.terminals.isRunning(id), let view = model.terminals.view(for: id) else { return nil }
        // Output already on screen goes to the other watchers first; the new one gets it in the screen.
        flushOutput(id)
        let screen = TerminalCapture.screen(of: view)
        return RemoteServer.TerminalStart(cols: screen.cols, rows: screen.rows, screen: screen.ansi())
    }

    private func terminalOutput(_ id: UUID, _ bytes: ArraySlice<UInt8>) {
        counters["tapped", default: 0] += bytes.count
        guard watched.contains(id) else { return }
        counters["buffered", default: 0] += bytes.count
        outputBuffers[id, default: Data()].append(contentsOf: bytes)
        guard !flushScheduled else { return }
        flushScheduled = true
        // Coalesce a burst into one frame per ~16 ms.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                for id in Array(self.outputBuffers.keys) { self.flushOutput(id) }
            }
        }
    }

    /// When a dropped key last told the phone why (at most once per session every 10 s).
    @ObservationIgnored private var droppedInputNoticed: [UUID: Date] = [:]

    /// Keys from a phone that this session can't take: a highlighted line on the phone's screen
    /// only (the Mac's own terminal is untouched; the next redraw clears it).
    private func noticeDroppedInput(_ id: UUID, readOnly: Bool) {
        counters["inputDropped", default: 0] += 1
        let now = Date()
        if let last = droppedInputNoticed[id], now.timeIntervalSince(last) < 10 { return }
        droppedInputNoticed[id] = now
        let message = readOnly
            ? String(localized: "This session is read-only (an older session helper's). Restart it to type.")
            : String(localized: "This terminal isn't running on the Mac. Restart it to type.")
        flushOutput(id)
        server?.sendOutput(sessionID: id, bytes: Data("\r\n\u{1b}[7m ClaudeDeck: \(message) \u{1b}[0m\r\n".utf8))
    }

    private func flushOutput(_ id: UUID) {
        guard let bytes = outputBuffers.removeValue(forKey: id), !bytes.isEmpty else { return }
        counters["sent", default: 0] += bytes.count
        server?.sendOutput(sessionID: id, bytes: bytes)
    }

    /// The grid changed: once it settles, watchers get a fresh screen at the new size.
    private func terminalResized(_ id: UUID) {
        guard watched.contains(id) else { return }
        resizeTasks[id]?.cancel()
        resizeTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.resizeTasks[id] = nil
            self.server?.restartTerminal(sessionID: id)
        }
    }

    private func terminalExited(_ id: UUID) {
        guard watched.contains(id) else { return }
        flushOutput(id)
        server?.terminalEnded(sessionID: id)
    }

    // MARK: Host — conversation for remotes

    /// Parsed transcripts by session: reused while the file doesn't change, and only what was
    /// added is read when it grows (a phone polls an open conversation every few seconds).
    /// The sessions read most recently only: a long-running host would otherwise keep them all.
    @ObservationIgnored private var historyCache = RecentCache<UUID, (path: String, size: Int, reader: ConversationLog.Reader, tokens: Int?)>(limit: 8)
    /// Requests waiting for a read already under way, by session.
    @ObservationIgnored private var historyWaiting: [UUID: [(before: String?, after: String?, limit: Int, reply: @Sendable (ChatPage?) -> Void)]] = [:]

    private func history(_ id: UUID, before: String?, after: String?, limit: Int, reply: @escaping @Sendable (ChatPage?) -> Void) {
        // The hook's path follows /clear (a new transcript); the deck's is the one it resumed.
        guard let model, let path = model.hookStatuses[id]?.transcriptPath ?? model.deck.transcriptPath(for: id) else {
            reply(nil)
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.intValue ?? 0
        if let cached = historyCache[id], cached.path == path, cached.size == size {
            var page = cached.reader.page(before: before, after: after, limit: limit)
            page.contextTokens = cached.tokens
            page.agentNotes = model.agentNotes[id] ?? []
            reply(page)
            return
        }
        // One read at a time per session; requests coming in meanwhile wait for the next one.
        let reading = historyWaiting[id] != nil
        historyWaiting[id, default: []].append((before, after, limit, reply))
        guard !reading else { return }
        readHistory(id, path: path)
    }

    /// Reads what the transcript gained and answers the requests waiting when the read began.
    /// Requests that came in during the read get another one: lines written after this read
    /// started (Claude's reply right after a tool call) would otherwise be missing from their
    /// page, and nothing else asks again until the phone's next poll.
    private func readHistory(_ id: UUID, path: String) {
        let previous = historyCache[id].flatMap { $0.path == path ? $0.reader : nil } ?? ConversationLog.Reader()
        let answering = historyWaiting[id]?.count ?? 0
        Task { @MainActor [weak self] in
            let url = URL(fileURLWithPath: path)
            let (reader, tokens) = await Task.detached {
                var reader = previous
                // Shorter than what was read: rewritten, read it again.
                if !reader.read(url) {
                    reader = ConversationLog.Reader()
                    _ = reader.read(url)
                }
                return (reader, Transcript.contextTokens(of: url))
            }.value
            guard let self else { return }
            // Keyed by what was read: a line still being written makes the next request read on.
            self.historyCache[id] = (path, Int(reader.offset), reader, tokens)
            let notes = self.model?.agentNotes[id] ?? []
            var waiting = self.historyWaiting[id] ?? []
            let answered = Array(waiting.prefix(answering))
            waiting.removeFirst(answered.count)
            for request in answered {
                var page = reader.page(before: request.before, after: request.after, limit: request.limit)
                page.contextTokens = tokens
                page.agentNotes = notes
                request.reply(page)
            }
            guard !waiting.isEmpty else {
                self.historyWaiting[id] = nil
                return
            }
            self.historyWaiting[id] = waiting
            // The path follows /clear; no transcript any more: nothing to answer with.
            guard let model = self.model, let next = model.hookStatuses[id]?.transcriptPath ?? model.deck.transcriptPath(for: id) else {
                self.historyWaiting[id] = nil
                for request in waiting { request.reply(nil) }
                return
            }
            self.readHistory(id, path: next)
        }
    }

    /// Sessions with a `conversationChanged` on its way (a burst of lines sends one).
    @ObservationIgnored private var conversationNotices: Set<UUID> = []

    /// The transcript grew: phones with the conversation open ask for what's new right away
    /// instead of at their next poll.
    private func transcriptChanged(_ id: UUID) {
        guard let server, server.openConversations.contains(id), conversationNotices.insert(id).inserted else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            self.conversationNotices.remove(id)
            self.server?.conversationChanged(sessionID: id)
        }
    }

    // MARK: Host — edits for remotes

    /// The tracker of the session's transcript (shared with the Edits page) and its folder; nil
    /// for a session without a transcript. Only a remote's request reads the transcript.
    private func editsSource(_ id: UUID) -> (tracker: SessionChangesTracker, root: String)? {
        guard let model, let session = model.deck.session(id), session.kind == .claude,
              let path = model.hookStatuses[id]?.transcriptPath ?? model.deck.transcriptPath(for: id) else { return nil }
        let root = session.workingDirectory ?? model.deck.project(session.projectID)?.path ?? "/"
        return (EditsTrackers.tracker(for: path), root)
    }

    private func edits(_ id: UUID, after: String?, reply: @escaping @Sendable (RemoteEditsPage?) -> Void) {
        guard let (tracker, root) = editsSource(id) else { reply(nil); return }
        Task.detached {
            // Reads only what the transcript gained since the last poll.
            let polled = await tracker.poll()
            let latest = await tracker.latest
            let changes = polled ?? latest ?? SessionChanges()
            reply(RemoteEdits.page(changes, after: after, root: root))
        }
    }

    private func netDiff(_ id: UUID, path: String, reply: @escaping @Sendable (RemoteNetDiff?) -> Void) {
        guard let (tracker, _) = editsSource(id) else { reply(nil); return }
        Task.detached {
            let polled = await tracker.poll()
            let latest = await tracker.latest
            reply(RemoteEdits.netDiff(polled ?? latest ?? SessionChanges(), path: path))
        }
    }

    /// Question prompts being answered from a phone (keys still going in), by tool call.
    @ObservationIgnored private var answeringQuestions: Set<String> = []

    /// Answers the AskUserQuestion prompt on screen by typing what the user would. Only for the
    /// call the hook says is waiting, read back from the transcript (the keys depend on its shape).
    private func answerQuestion(_ id: UUID, toolUseID: String, answers: [QuestionAnswer], reply: @escaping @Sendable (Bool) -> Void) {
        guard let model, model.deck.session(id)?.kind == .claude, model.terminals.isRunning(id),
              model.status(of: id).display == .activity(.needsAnswer),
              let hook = model.hookStatuses[id], hook.toolUseID == nil || hook.toolUseID == toolUseID,
              !answeringQuestions.contains(toolUseID)
        else { reply(false); return }
        history(id, before: nil, after: nil, limit: 40) { [weak self] page in
            Task { @MainActor in
                // The latest question, still unanswered, is the one the phone answered.
                guard let self, let entry = page?.entries.last(where: { $0.questions != nil }), entry.id == toolUseID,
                      entry.result == nil, let questions = entry.questions,
                      let keys = QuestionKeys.keys(for: questions, answers: answers),
                      self.model?.status(of: id).display == .activity(.needsAnswer),
                      self.answeringQuestions.insert(toolUseID).inserted
                else { reply(false); return }
                reply(true)
                for key in keys {
                    guard let model = self.model, model.terminals.isRunning(id) else { break }
                    model.terminals.type(key, into: id)
                    try? await Task.sleep(for: .milliseconds(300))
                }
                self.answeringQuestions.remove(toolUseID)
            }
        }
    }

    /// A new Claude session from the phone; the first message goes in once Claude is ready.
    private func startSession(in projectID: UUID, prompt: String?) -> UUID? {
        guard let model, model.deck.project(projectID) != nil else { return nil }
        let title = prompt?.split(separator: "\n").first.map(String.init)
        guard let id = model.newSession(in: projectID, title: title.flatMap { $0.isEmpty ? nil : $0 }) else { return nil }
        publishSnapshot()
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let launched = Date()
            Task { @MainActor [weak self] in
                // Like an automation: wait for this process's first hook (Claude is up), then a moment for the input box.
                for _ in 0..<120 {
                    if let hook = self?.model?.hookStatuses[id], hook.updatedAt >= launched { break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                try? await Task.sleep(for: .seconds(1))
                self?.sendPrompt(id, text: prompt)
            }
        }
        return id
    }

    /// A message from the phone: typed into the session like the user would. Not while a prompt is
    /// on screen (Enter would answer it).
    private func sendPrompt(_ id: UUID, text: String) {
        guard let model, model.deck.session(id)?.kind == .claude, model.terminals.isRunning(id),
              !model.status(of: id).display.isBlocked
        else { return }
        // Its account is used up: it moves first and gets the message once it is back.
        if model.holdForAccountMove(id) {
            model.enqueue(id, text: text)
            return
        }
        model.terminals.type(text.trimmingCharacters(in: .whitespacesAndNewlines) + "\r", into: id)
    }

    /// Files from the phone, kept a week (Claude may read them again later in the conversation).
    /// In the temporary folder: its path has no spaces (Application Support does), which would end
    /// the @mention.
    private var uploadsFolder: URL { FileManager.default.temporaryDirectory.appending(path: RemoteUpload.folderName) }

    /// A message with files: saved under `uploadsFolder`, then each image pasted on its own (so
    /// Claude Code attaches it), then the other files as @mentions with the text, then Enter.
    /// Returns why not, or nil when it's going in.
    private func sendPrompt(_ id: UUID, text: String, files: [RemoteUpload]) -> String? {
        guard let model, model.deck.session(id)?.kind == .claude, model.terminals.isRunning(id) else {
            return String(localized: "This session isn't running on the other Mac.")
        }
        guard !model.status(of: id).display.isBlocked else { return String(localized: "Answer the prompt above first") }
        let saved: (images: [String], others: [String])
        do { saved = try saveUploads(files) } catch {
            return String(localized: "Couldn't save the files on the other Mac: \(error.localizedDescription)")
        }
        put(saved, text: text, submit: true, into: id)
        return nil
    }

    /// Files dropped / pasted into a terminal on another Mac: like `sendPrompt` without Enter, so
    /// the user goes on typing. A plain terminal gets the paths.
    private func pasteFiles(_ id: UUID, files: [RemoteUpload]) -> String? {
        guard let model, let session = model.deck.session(id), model.terminals.isRunning(id) else {
            return String(localized: "This session isn't running on the other Mac.")
        }
        guard session.kind != .claude || !model.status(of: id).display.isBlocked else { return String(localized: "Answer the prompt above first") }
        let saved: (images: [String], others: [String])
        do { saved = try saveUploads(files) } catch {
            return String(localized: "Couldn't save the files on the other Mac: \(error.localizedDescription)")
        }
        if session.kind == .claude {
            put(saved, text: "", submit: false, into: id)
        } else {
            // The folder and names have no spaces: no quoting needed.
            model.terminals.paste((saved.images + saved.others).joined(separator: " ") + " ", into: id)
        }
        return nil
    }

    /// The mode under Claude Code's input box, after Shift+Tab when `cycle` (not while a prompt is
    /// showing: there Shift+Tab means something else).
    private func permissionMode(_ id: UUID, cycle: Bool, reply: @escaping @Sendable (String?) -> Void) {
        guard let model, model.deck.session(id)?.kind == .claude, model.terminals.isRunning(id) else { reply(nil); return }
        let press = cycle && !model.status(of: id).display.isBlocked
        if press { model.terminals.type("\u{1B}[Z", into: id) }
        Task { @MainActor [weak self] in
            if press { try? await Task.sleep(for: .milliseconds(400)) }
            guard let view = self?.model?.terminals.view(for: id) else { reply(nil); return }
            let lines = TerminalCapture.screen(of: view, scrollback: 0).lines.suffix(8).map { $0.map(\.text).joined() }
            reply(PermissionModeLine.mode(in: Array(lines)))
        }
    }

    /// Writes the files to a new folder under `uploadsFolder` (dropping folders older than a week).
    private func saveUploads(_ files: [RemoteUpload]) throws -> (images: [String], others: [String]) {
        let fileManager = FileManager.default
        let week = Date().addingTimeInterval(-7 * 24 * 3600)
        for old in (try? fileManager.contentsOfDirectory(at: uploadsFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < week { try? fileManager.removeItem(at: old) }
        }
        let folder = uploadsFolder.appending(path: "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4))")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var images: [String] = []
        var others: [String] = []
        var used: Set<String> = []
        for file in files {
            var name = RemoteUpload.safeName(file.name)
            while used.contains(name) { name = "1-" + name }
            used.insert(name)
            let url = folder.appending(path: name)
            try file.data.write(to: url)
            if RemoteUpload.imageExtensions.contains(url.pathExtension.lowercased()) { images.append(url.path) } else { others.append(url.path) }
        }
        return (images, others)
    }

    /// Each image pasted on its own (a pasted image path becomes an attachment only alone), then
    /// the other files as @mentions with the text, then Enter when `submit`.
    private func put(_ saved: (images: [String], others: [String]), text: String, submit: Bool, into id: UUID) {
        let body = (saved.images.isEmpty ? "" : " ") + saved.others.map { "@\($0) " }.joined() + text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor [weak self] in
            for path in saved.images {
                guard let model = self?.model, model.terminals.isRunning(id) else { return }
                model.terminals.paste(path, into: id)
                // Claude Code reads the image before the next paste.
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard let model = self?.model, model.terminals.isRunning(id) else { return }
            if !body.trimmingCharacters(in: .whitespaces).isEmpty {
                model.terminals.paste(body, into: id)
                try? await Task.sleep(for: .milliseconds(500))
            }
            if submit { model.terminals.type("\r", into: id) }
        }
    }

    // MARK: Host — iPhone pushes

    func setAPNs(_ credentials: APNsCredentials?) {
        local.apns = credentials
        apnsToken = nil
        saveLocal()
    }

    func removePushDevice(_ token: Data) {
        local.pushDevices.removeAll { $0.token == token }
        saveLocal()
    }

    private func registerPush(_ device: PushDevice) {
        guard let devices = local.pushDevices.registering(device) else { return }
        local.pushDevices = devices
        saveLocal()
    }

    /// A session needs the user: tell the phones that aren't connected (a connected phone shows
    /// its own alert). Unlike the Mac's banner, this isn't skipped when the session is on screen here.
    /// A phone silent for longer than its pings allow has gone without closing: it gets the push
    /// too (same collapse id as its own alert, so one replaces the other if both arrive).
    private func push(_ event: AttentionEvent) {
        guard model?.deck.settings.remoteHost == true, let credentials = local.apns, !local.unreadSecrets.contains(.apnsKey),
              !local.pushDevices.isEmpty else { return }
        let connected = server?.pushTokensHeard(within: RemoteServer.pushSilence) ?? []
        let devices = local.pushDevices.filter { !connected.contains($0.token) }
        guard !devices.isEmpty else { return }
        let stamp = event.activity == .needsPermission ? model?.pendingPermissionStamp(event.sessionID)?.timeIntervalSince1970 : nil
        let payload = APNs.payload(title: event.title, subtitle: Self.hostName, body: event.body, sessionID: event.sessionID,
                                   permissionStamp: stamp, blocked: event.activity.isBlocked)
        send(payload, to: devices, credentials: credentials, collapseID: event.sessionID.uuidString)
    }

    /// A notice that isn't about a session (a failed ServerPlan deploy): to every paired phone,
    /// connected or not, since older phones don't show anything for it from the snapshot.
    func pushNotice(title: String, body: String, collapseID: String, threadID: String = "serverplan") {
        guard model?.deck.settings.remoteHost == true, let credentials = local.apns, !local.pushDevices.isEmpty else { return }
        let payload = APNs.noticePayload(title: title, subtitle: Self.hostName, body: body, threadID: threadID, sound: true)
        send(payload, to: local.pushDevices, credentials: credentials, collapseID: collapseID)
    }

    /// A session left the owner a decision: every paired phone that isn't connected right now (a
    /// connected one shows it in its list) gets a notice, while notifications are on.
    private func pushDecision(_ decision: OwnerDecision) {
        guard model?.deck.settings.notifications == true, model?.deck.settings.remoteHost == true,
              let credentials = local.apns, !local.unreadSecrets.contains(.apnsKey) else { return }
        let connected = server?.pushTokensHeard(within: RemoteServer.pushSilence) ?? []
        let devices = local.pushDevices.filter { !connected.contains($0.token) }
        guard !devices.isEmpty else { return }
        let title = decision.project.isEmpty ? String(localized: "Decision needed") : String(localized: "Decision needed — \(decision.project)")
        let payload = APNs.noticePayload(title: title, subtitle: Self.hostName, body: String(decision.question.prefix(300)),
                                         threadID: "decisions", sound: true, info: ["decision": decision.id],
                                         badge: model?.ownerWaitingCount)
        // A tap opens Your Decisions on a phone that knows `decision` (older ones just open).
        send(payload, to: devices, credentials: credentials, collapseID: decision.id)
    }

    /// A session posted a needs-action message or asked a question in the Owner Inbox: every
    /// paired phone that isn't connected right now (a connected one shows its own banner) gets
    /// it, while notifications are on, whatever the read mark (the owner may be away from the
    /// Mac). A tap opens the inbox at the message (`inbox` in the payload).
    private func pushInbox(_ message: InboxMessage) {
        guard message.needsAction, message.kind == .post || message.kind == .ask,
              model?.deck.settings.notifications == true, model?.deck.settings.remoteHost == true,
              let credentials = local.apns, !local.unreadSecrets.contains(.apnsKey) else { return }
        let connected = server?.pushTokensHeard(within: RemoteServer.pushSilence) ?? []
        let devices = local.pushDevices.filter { !connected.contains($0.token) }
        guard !devices.isEmpty else { return }
        let title = message.project.isEmpty ? String(localized: "Owner Inbox") : String(localized: "Owner Inbox — \(message.project)")
        let body = message.body.isEmpty ? message.title : message.title + "\n" + String(message.body.prefix(300))
        let payload = APNs.noticePayload(title: title, subtitle: Self.hostName, body: body, threadID: "inbox", sound: true,
                                         info: ["inbox": message.id], badge: model?.ownerWaitingCount)
        send(payload, to: devices, credentials: credentials, collapseID: "inbox-\(message.id)")
    }

    /// The Portfolio's daily digest: every paired phone, connected or not (nothing on the phone
    /// shows it otherwise), while the host is on. A tap opens "Waiting on you" (`portfolio`).
    func pushPortfolioDigest(title: String, body: String) {
        guard model?.deck.settings.remoteHost == true, let credentials = local.apns, !local.unreadSecrets.contains(.apnsKey),
              !local.pushDevices.isEmpty else { return }
        let payload = APNs.noticePayload(title: title, subtitle: Self.hostName, body: body, threadID: "portfolio", sound: true,
                                         info: ["portfolio": "owner"], badge: model?.ownerWaitingCount)
        send(payload, to: local.pushDevices, credentials: credentials, collapseID: "portfolio-digest")
    }

    func sendTestPush() {
        guard let credentials = local.apns, !local.unreadSecrets.contains(.apnsKey) else { return }
        let payload = APNs.payload(title: "ClaudeDeck", subtitle: Self.hostName, body: String(localized: "Notifications from this Mac work."),
                                   sessionID: UUID(), permissionStamp: nil, blocked: false)
        send(payload, to: local.pushDevices, credentials: credentials, collapseID: "test")
    }

    private func send(_ payload: Data, to devices: [PushDevice], credentials: APNsCredentials, collapseID: String) {
        // Apple wants the provider token reused for 20–60 minutes.
        let now = Date()
        if apnsToken == nil || now.timeIntervalSince(apnsToken!.issuedAt) > 50 * 60 {
            guard let value = try? APNs.token(credentials, issuedAt: now) else {
                pushStatus = String(localized: "The .p8 key can't be read.")
                return
            }
            apnsToken = (value, now)
        }
        guard let token = apnsToken?.value else { return }
        for device in devices {
            Task { @MainActor [weak self] in
                let result = await APNs.send(payload, to: device, token: token, collapseID: collapseID)
                guard let self else { return }
                switch result {
                case .sent:
                    self.pushStatus = String(localized: "Last notification sent to \(device.name).")
                case .unregistered:
                    self.removePushDevice(device.token)
                    self.pushStatus = String(localized: "\(device.name) no longer accepts notifications; removed.")
                case .failed(let reason):
                    if reason == "ExpiredProviderToken" || reason == "InvalidProviderToken" { self.apnsToken = nil }
                    self.pushStatus = String(localized: "Notification to \(device.name) failed: \(reason)")
                }
            }
        }
    }

    // MARK: Remote — live terminals

    /// A remote terminal tab appeared: stream that session into `sink`.
    func attachTerminal(_ id: UUID, sink: RemoteTerminalSink) {
        sinks[id] = sink
        terminalStates[id] = .waiting
        hostConnection?.openTerminal(id)
        hostConnection?.send(.markSeen(sessionID: id))
    }

    /// The tab went away (closed, or not shown any more).
    func detachTerminal(_ id: UUID, sink: RemoteTerminalSink) {
        guard sinks[id] === sink else { return }
        sinks[id] = nil
        terminalStates[id] = nil
        hostConnection?.closeTerminal(id)
    }

    func sendTerminalInput(_ id: UUID, data: Data) {
        counters["input", default: 0] += data.count
        guard terminalStates[id] == .live else { return }
        counters["inputSent", default: 0] += data.count
        hostConnection?.sendInput(id, data: data)
    }

    /// Visible text of the open remote terminals and of the host's watched sessions (DebugSnapshot).
    func debugScreens() -> [UUID: String] {
        var result: [UUID: String] = [:]
        for (id, sink) in sinks {
            if let container = sink as? RemoteTerminalContainer { result[id] = Self.debugText(TerminalCapture.screen(of: container.terminal, scrollback: 0)) }
        }
        for id in watched {
            if let view = model?.terminals.view(for: id) { result[id] = Self.debugText(TerminalCapture.screen(of: view, scrollback: 0)) }
        }
        return result
    }

    private static func debugText(_ screen: TermScreen) -> String {
        "\(screen.cols)x\(screen.rows)\n" + screen.visibleText
    }

    /// Title of a remote terminal tab: the session's name on the other Mac.
    @ObservationIgnored nonisolated(unsafe) static weak var current: RemoteController?

    static func tabTitle(_ id: UUID) -> String {
        current?.terminalNames[id] ?? String(localized: "Other Mac")
    }

    /// Ask the host for the screen again (the local grid was disturbed).
    func redrawTerminal(_ id: UUID) {
        guard sinks[id] != nil else { return }
        hostConnection?.openTerminal(id)
    }

    // MARK: Remote

    /// The host this Mac connects to: a pasted link first, then the chosen (or newest) host in iCloud Drive.
    var pairing: RemotePairing? { fixedPairing ?? passwordPairing(addresses: discoveredMacs) }

    /// A host known by its record (pasted link or iCloud Drive), its local-network address first.
    private var fixedPairing: RemotePairing? {
        guard var record = recordPairing else { return nil }
        let local = lanHosts.filter { $0.hostID == record.id }.map(\.address)
        record.addresses = local + record.addresses.filter { !local.contains($0) }
        return record
    }

    private var recordPairing: RemotePairing? {
        if let manual = local.manualPairing {
            // iCloud may have a newer record of the same host (new address or key).
            if let newer = availableHosts.first(where: { $0.id == manual.id }) { return newer }
            return manual
        }
        if let id = local.pairedHostID, let chosen = availableHosts.first(where: { $0.id == id }) { return chosen }
        return availableHosts.first
    }

    /// Browses the local network while hosting on it, only to learn whether macOS lets this
    /// app use it (Settings › Remote shows how to turn it on).
    private func updateLANPermissionProbe(_ on: Bool) {
        if on, lanPermissionProbe == nil {
            let probe = RemoteDiscovery()
            probe.onDeniedChange = { [weak self] denied in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.localNetworkDenied = denied
                    if denied { peerLog.error("Local Network access is off for ClaudeDeck: devices on this network can't connect") }
                }
            }
            probe.start()
            lanPermissionProbe = probe
        } else if !on, let probe = lanPermissionProbe {
            probe.stop()
            lanPermissionProbe = nil
            localNetworkDenied = false
        }
    }

    /// Starts / stops browsing the local network with the remote side.
    private func updateLANDiscovery(_ on: Bool) {
        if on, lanDiscovery == nil {
            let discovery = RemoteDiscovery()
            discovery.onChange = { [weak self] hosts in
                MainActor.assumeIsolated { self?.lanHostsChanged(hosts) }
            }
            discovery.start()
            lanDiscovery = discovery
        } else if !on, let discovery = lanDiscovery {
            discovery.stop()
            lanDiscovery = nil
            lanHosts = []
        }
    }

    private func lanHostsChanged(_ hosts: [DiscoveredHost]) {
        let others = hosts.filter { $0.hostID != local.hostID }
        guard others != lanHosts else { return }
        lanHosts = others
        // At home now: try the local path if we're not connected.
        if connection != .connected, model?.deck.settings.remoteClient == true { reconnect(force: true) }
    }

    /// The password's key and every candidate address, the last one that worked first.
    private func passwordPairing(addresses: [String]) -> RemotePairing? {
        guard let key = local.passwordKey else { return nil }
        var list: [String] = []
        // Local network first (at home), then the Tailscale address that worked last, then the rest.
        for address in lanHosts.map(\.address) + [local.lastHostAddress].compactMap({ $0 }) + addresses + (Self.allowLoopback ? ["127.0.0.1"] : [])
        where !list.contains(address) {
            list.append(address)
        }
        guard !list.isEmpty else { return nil }
        let name = snapshot?.hostName ?? String(localized: "Other Mac")
        return RemotePairing(id: Self.passwordHostID, hostName: name, addresses: list, port: Self.connectPort, key: key, updatedAt: Date())
    }

    func choose(host id: UUID) {
        local.pairedHostID = id
        local.manualPairing = nil
        saveLocal()
        reconnect(force: true)
    }

    /// Pasted `claudedeck://pair?…` link. False when it isn't one.
    @discardableResult
    func pair(link: String) -> Bool {
        guard let pairing = RemotePairing.parse(link: link), pairing.id != local.hostID else { return false }
        local.manualPairing = pairing
        local.pairedHostID = pairing.id
        saveLocal()
        reconnect(force: true)
        return true
    }

    /// A pairing link opened from outside the app (browser, Messages…): asks first, since it
    /// replaces this Mac's pairing, then shows that host's sessions in the sidebar.
    func confirmPairing(link: String) {
        model?.openMainWindow?()
        NSApp.activate()
        let alert = NSAlert()
        guard let pairing = RemotePairing.parse(link: link), pairing.id != local.hostID else {
            alert.messageText = String(localized: "This pairing link can't be used")
            alert.informativeText = RemotePairing.parse(link: link) == nil
                ? String(localized: "The link is incomplete or damaged. Copy it again on the hosting Mac (Settings › Remote).")
                : String(localized: "This is the link of this Mac. Open it on the other Mac.")
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runAsSheet()
            return
        }
        alert.messageText = String(localized: "Show the sessions of “\(pairing.hostName)”?")
        alert.informativeText = String(localized: "This Mac will connect to \(pairing.addresses.joined(separator: ", ")) and show that Mac's sessions in the sidebar. Only continue if you copied this link from your own Mac.")
        alert.addButton(withTitle: String(localized: "Pair"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runAsSheet() == .alertFirstButtonReturn, let model else { return }
        if !model.deck.settings.remoteClient {
            model.mutate { $0.settings.remoteClient = true }
            refresh()
        }
        pair(link: link)
    }

    func forgetPairing() {
        local.manualPairing = nil
        local.pairedHostID = nil
        saveLocal()
        reconnect(force: true)
    }

    private func pairingFolderChanged() {
        loadAvailableHosts()
        if model?.deck.settings.remoteHost == true { publishPairing() }
        // A changed key or address of our host: use it now.
        if let pairing = fixedPairing, let connectedPairing, connectedPairing.id != Self.passwordHostID, pairing.addresses != connectedPairing.addresses || pairing.key != connectedPairing.key || pairing.port != connectedPairing.port {
            reconnect(force: true)
        } else if connection == .noHost || isWaiting {
            reconnect(force: true)
        }
    }

    private var isWaiting: Bool {
        switch connection {
        case .retrying, .refused: true
        default: false
        }
    }

    private func loadAvailableHosts() {
        guard let folder = Self.pairingFolder else { availableHosts = []; return }
        let hosts = RemotePairingFolder.readAll(in: folder).filter { $0.id != local.hostID }
        if hosts != availableHosts { availableHosts = hosts }
    }

    private func networkChanged() {
        if model?.deck.settings.remoteHost == true { refreshAddresses() }
        let wrongPassword = connectedPairing?.id == Self.passwordHostID && { if case .refused = connection { true } else { false } }()
        if isWaiting, !wrongPassword { reconnect(force: true) }
    }

    private func reconnect(force: Bool) {
        guard model?.deck.settings.remoteClient == true else { return }
        if hostConnection != nil || discoveryTask != nil, !force { return }
        loadAvailableHosts()
        retryTask?.cancel()
        discoveryTask?.cancel()
        discoveryTask = nil
        hostConnection?.close()
        hostConnection = nil
        if force { retryDelay = 2 }
        if let fixed = fixedPairing {
            connect(fixed)
            return
        }
        guard local.passwordKey != nil else {
            connection = .noHost
            snapshot = nil
            return
        }
        // Password: ask Tailscale which Macs are online, then try them in turn.
        connection = .connecting
        discoveryTask = Task { @MainActor [weak self] in
            let status = await Task.detached { Tailscale.status() }.value
            guard let self, !Task.isCancelled else { return }
            self.discoveryTask = nil
            self.discoveredMacs = (status?.onlineMacs ?? []).filter { $0 != status?.dnsName }
            guard let pairing = self.passwordPairing(addresses: self.discoveredMacs) else {
                self.scheduleRetry(reason: String(localized: "No other Mac found on the local network or in Tailscale"), after: 15)
                return
            }
            self.connect(pairing)
        }
    }

    private func connect(_ pairing: RemotePairing) {
        connectedPairing = pairing
        connection = .connecting
        let next = RemoteHostConnection(pairing: pairing, deviceName: Self.hostName)
        next.onStateChange = { [weak self, weak next] state in
            MainActor.assumeIsolated {
                guard let self, let next, self.hostConnection === next else { return }
                self.connectionChanged(state)
            }
        }
        next.onSnapshot = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.received(snapshot) }
        }
        next.onPermissionResult = { [weak self] id, _, applied in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.answering.remove(id)
                self.answerError = applied ? nil : String(localized: "That prompt was already answered or changed on the other Mac.")
            }
        }
        next.onTerminalStart = { [weak self] id, cols, rows, screen in
            MainActor.assumeIsolated {
                guard let self, let sink = self.sinks[id] else { return }
                self.terminalStates[id] = .live
                sink.start(cols: cols, rows: rows, screen: screen)
            }
        }
        next.onTerminalOutput = { [weak self] id, bytes in
            MainActor.assumeIsolated {
                self?.counters["received", default: 0] += bytes.count
                self?.sinks[id]?.feed(bytes)
            }
        }
        next.onTerminalEnded = { [weak self] id in
            MainActor.assumeIsolated {
                guard let self, self.sinks[id] != nil else { return }
                self.terminalStates[id] = .ended
            }
        }
        // A session this Mac started there: show its terminal.
        next.onSessionStarted = { [weak self] id in
            MainActor.assumeIsolated { self?.model?.openRemoteTerminal(id) }
        }
        next.onPastConversations = { [weak self] projectID, items in
            MainActor.assumeIsolated { self?.hostPastConversations[projectID] = items }
        }
        next.onFileReply = { [weak self] message in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch message {
                case .directory(let projectID, let path, let entries, let error):
                    self.hostDirectories[Self.fileKey(projectID, path)] = RemoteDirectoryState(entries: entries, error: error)
                case .fileChunk(let projectID, let path, let offset, let total, let data, let error):
                    self.hostTransfers.received(projectID, path: path, offset: offset, total: total, data: data, error: error)
                case .uploadAck(let projectID, let folder, let name, let received, let path, let error):
                    self.hostTransfers.acknowledged(projectID, folder: folder, name: name, received: received, path: path, error: error)
                default: break
                }
            }
        }
        next.onPromptResult = { [weak self] id, error in
            MainActor.assumeIsolated {
                guard let self, self.uploads[id] == .sending else { return }
                if let error { self.uploadFailed(id, error) } else { self.uploads[id] = nil }
            }
        }
        hostConnection = next
        next.start()
    }

    private func connectionChanged(_ state: RemoteHostConnection.State) {
        switch state {
        case .connecting:
            connection = .connecting
        case .connected:
            connection = .connected
            retryDelay = 2
            // Open tabs pick up where they were (fresh screen from the host).
            for id in sinks.keys {
                terminalStates[id] = .waiting
                hostConnection?.openTerminal(id)
            }
            // Remember the Tailscale address only: a Bonjour name is tried first anyway when present.
            if connectedPairing?.id == Self.passwordHostID, let address = hostConnection?.connectedAddress,
               RemoteBonjour.serviceName(of: address) == nil, address != local.lastHostAddress {
                local.lastHostAddress = address
                saveLocal()
            }
        case .disconnected(let reason):
            hostTransfers.connectionLost()
            scheduleRetry(reason: reason, after: retryDelay)
            retryDelay = min(retryDelay * 2, 30)
        case .refused(let reason):
            hostConnection = nil
            connection = .refused(reason)
            answering = []
            // A wrong password stays wrong (and would count against the host's limit): wait for
            // a new one. A record-based key may still arrive through iCloud: retry slowly.
            if connectedPairing?.id == Self.passwordHostID {
                retryTask?.cancel()
            } else {
                scheduleRetry(reason: reason, after: 60, keepState: true)
            }
        }
    }

    private func scheduleRetry(reason: String, after delay: TimeInterval, keepState: Bool = false) {
        hostConnection = nil
        answering = []
        if !keepState { connection = .retrying(reason, at: Date().addingTimeInterval(delay)) }
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.reconnect(force: false)
        }
    }

    private func disconnect() {
        retryTask?.cancel()
        discoveryTask?.cancel()
        discoveryTask = nil
        hostConnection?.close()
        hostConnection = nil
        connectedPairing = nil
        connection = .off
        snapshot = nil
        answering = []
        model?.onCountsChanged?()
    }

    private func received(_ new: RemoteSnapshot) {
        let fresh = RemoteSnapshot.newAttention(from: snapshot, to: new)
        let cleared = (snapshot?.sessions ?? []).filter { old in
            old.attentionKey != nil && new.session(old.id)?.attentionKey != old.attentionKey
        }.map(\.id)
        snapshot = new
        for session in new.sessions where terminalNames[session.id] != session.name { terminalNames[session.id] = session.name }
        // A watched session that started again on the host: reopen its stream.
        for id in sinks.keys where terminalStates[id] == .ended && new.session(id)?.state != nil && new.session(id)?.state != .notStarted {
            terminalStates[id] = .waiting
            hostConnection?.openTerminal(id)
        }
        if !cleared.isEmpty { onAttentionCleared?(cleared) }
        // A prompt that went away was answered (here or on the host).
        answering = answering.filter { new.session($0)?.permissionStamp != nil }
        for session in fresh { onAttention?(session, new.hostName) }
        model?.onCountsChanged?()
    }

    /// Allow / Deny from the sidebar or a notification. False when not connected or not that prompt.
    @discardableResult
    func answer(_ id: UUID, stamp: Double?, approve: Bool) -> Bool {
        guard let stamp, let session = snapshot?.session(id), session.permissionStamp == stamp,
              let hostConnection, hostConnection.sendPermission(sessionID: id, stamp: stamp, approve: approve)
        else { return false }
        answering.insert(id)
        answerError = nil
        return true
    }

    // MARK: Remote — sessions on the other Mac

    /// The other Mac's projects (New Session sheet).
    var hostProjects: [RemoteProject] { snapshot?.projects ?? [] }
    /// The other Mac's project folders (its Files window), by `fileKey`.
    private(set) var hostDirectories: [String: RemoteDirectoryState] = [:]
    /// Downloads from / uploads to the other Mac's projects.
    let hostTransfers = RemoteTransferClient()

    static func fileKey(_ projectID: UUID, _ path: String) -> String { "\(projectID)|\(path)" }

    func listHostDirectory(_ projectID: UUID, path: String) {
        _ = hostConnection?.send(.listDirectory(projectID: projectID, path: path))
    }

    /// Text into one of its sessions' prompt (a file's @mention), without Enter.
    func insertIntoHostSession(_ id: UUID, text: String) {
        _ = hostConnection?.send(.sessionAction(sessionID: id, action: .insert(text)))
    }
    /// Earlier conversations of the other Mac's projects, newest first.
    private(set) var hostPastConversations: [UUID: [RemotePastConversation]] = [:]

    /// A new Claude session there; the first message goes in once Claude is up.
    func startHostSession(in projectID: UUID, prompt: String) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = hostConnection?.send(.startSession(projectID: projectID, prompt: text.isEmpty ? nil : text))
    }

    func startHostShell(in projectID: UUID, command: String) {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = hostConnection?.send(.startShell(projectID: projectID, command: text.isEmpty ? nil : text))
    }

    func resumeHostConversation(_ conversationID: String, in projectID: UUID) {
        _ = hostConnection?.send(.resumeConversation(projectID: projectID, conversationID: conversationID))
    }

    func loadHostPastConversations(_ projectID: UUID) {
        _ = hostConnection?.send(.pastConversationsRequest(projectID: projectID))
    }

    /// A closed session there, started again; the host doesn't answer, so its terminal opens now.
    func resumeHostSession(_ id: UUID) {
        guard hostConnection?.send(.resumeSession(sessionID: id)) == true else { return }
        model?.openRemoteTerminal(id)
    }

    func stopHostSession(_ id: UUID) {
        _ = hostConnection?.send(.stopSession(sessionID: id))
    }

    enum UploadState: Equatable { case sending, failed(String) }
    /// Files dropped / pasted into the other Mac's terminals, by session.
    private(set) var uploads: [UUID: UploadState] = [:]

    /// Files dropped / pasted into a terminal of the other Mac: it saves them and pastes them in.
    func pasteFiles(_ id: UUID, files: [RemoteUpload]) {
        guard !files.isEmpty, uploads[id] != .sending else { return }
        guard snapshot?.supports(RemoteSnapshot.Feature.files) == true else {
            uploadFailed(id, String(localized: "Update ClaudeDeck on the other Mac to send files."))
            return
        }
        guard files.reduce(0, { $0 + $1.data.count }) <= RemoteUpload.maxTotalBytes else {
            uploadFailed(id, String(localized: "Too large: up to 5 MB of files per message."))
            return
        }
        guard hostConnection?.send(.pasteFiles(sessionID: id, files: files)) == true else {
            uploadFailed(id, String(localized: "Waiting for the other Mac…"))
            return
        }
        uploads[id] = .sending
        Task { @MainActor [weak self] in
            // An older host skips the message without answering.
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.uploads[id] == .sending else { return }
            self.uploadFailed(id, String(localized: "The other Mac didn't answer. Update ClaudeDeck on it."))
        }
    }

    private func uploadFailed(_ id: UUID, _ message: String) {
        let state = UploadState.failed(message)
        uploads[id] = state
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.uploads[id] == state { self?.uploads[id] = nil }
        }
    }

    /// Remote sessions that need the user (dock badge).
    var attentionCount: Int {
        guard connection == .connected else { return 0 }
        return snapshot?.sessions.filter(\.needsAttention).count ?? 0
    }
}

extension RemoteSession {
    /// The host's sidebar state, with a terminal's program status when the host sends one.
    var displayState: DisplayState {
        guard state == .shell, let program, let programState = ProgramStatus.State(rawValue: program.state) else { return state.display }
        return .program(ProgramBadge(state: programState, exitCode: program.exitCode,
                                     kind: program.kind.flatMap(ProgramStatusReport.Kind.init(rawValue:)), ports: program.ports))
    }
}

extension RemoteSession.State {
    init?(_ display: DisplayState) {
        switch display {
        case .notStarted: self = .notStarted
        case .starting: self = .starting
        // Still a terminal on the wire (older remotes decide terminal vs conversation by it);
        // the program status goes in `RemoteSession.program`.
        case .shell, .program: self = .shell
        case .activity(let activity):
            switch activity {
            case .running: self = .running
            case .needsPermission: self = .needsPermission
            case .needsAnswer: self = .needsAnswer
            case .idle: self = .idle
            case .ended: self = .ended
            }
        }
    }

    var display: DisplayState {
        switch self {
        case .notStarted: .notStarted
        case .starting: .starting
        case .shell: .shell
        case .running: .activity(.running)
        case .needsPermission: .activity(.needsPermission)
        case .needsAnswer: .activity(.needsAnswer)
        case .idle: .activity(.idle)
        case .ended: .activity(.ended)
        }
    }
}

/// A folder of the other Mac's project, as it answered.
struct RemoteDirectoryState: Equatable {
    var entries: [RemoteFileEntry]
    var error: String?
}
