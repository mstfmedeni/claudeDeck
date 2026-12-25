import SwiftUI
import UserNotifications

// The Owner Inbox on the phone and iPad: the same conversation as the Mac's (OwnerInboxView.swift
// on the Mac), from a Mac with `RemoteSnapshot.Feature.inbox`. The snapshot carries the newest
// messages and every open one; older ones come a page at a time, a cut message's whole text on
// request. Replies and new messages go through the Mac's own reply / compose, so the session gets
// exactly what a reply written on the Mac gives it. The read mark is the Mac's (shared).

/// Settings › Owner Inbox › Open On (on this device).
enum InboxOpenOn: String, CaseIterable, Identifiable {
    case lastUsed, sessions, inbox
    var id: String { rawValue }
    static let key = "inbox.openOn"
    /// The last view shown (Sessions or Inbox), for Last Used.
    static let lastKey = "inbox.lastView"

    var title: String {
        switch self {
        case .lastUsed: String(localized: "Last Used")
        case .sessions: String(localized: "Sessions")
        case .inbox: String(localized: "Owner Inbox")
        }
    }

    /// Whether the app opens on the inbox.
    static var startsOnInbox: Bool {
        let defaults = UserDefaults.standard
        switch InboxOpenOn(rawValue: defaults.string(forKey: key) ?? "") ?? .lastUsed {
        case .lastUsed: return defaults.string(forKey: lastKey) == "inbox"
        case .sessions: return false
        case .inbox: return true
        }
    }

    static func remember(inbox: Bool) {
        UserDefaults.standard.set(inbox ? "inbox" : "sessions", forKey: lastKey)
    }
}

/// iPad: what the detail column shows. Inbox is the inbox selected in the list; Both shows it
/// beside the selected session (`besideKey`, on this device).
enum InboxPadMode: String, CaseIterable, Identifiable {
    case sessions, inbox, both
    var id: String { rawValue }
    static let besideKey = "inbox.padBeside"
    static let splitKey = "inbox.padSplit"

    var title: String {
        switch self {
        case .sessions: String(localized: "Sessions")
        case .inbox: String(localized: "Inbox")
        case .both: String(localized: "Both")
        }
    }

    var symbol: String {
        switch self {
        case .sessions: "terminal"
        case .inbox: "tray"
        case .both: "rectangle.split.2x1"
        }
    }
}

/// "Scroll to this bubble" (a notification, Next Open); the nonce makes the same id scroll again.
struct InboxScrollRequest: Equatable {
    let id: String
    let nonce = UUID()
}

/// "Show the inbox" (a notification tap): every window's root takes it.
struct InboxShowRequest: Equatable {
    let token = UUID()
}

/// The inbox's state on this device, shared by every window: the draft, the quoted message, the
/// target, the filter, older pages and whole messages fetched.
@MainActor
@Observable
final class PhoneInbox {
    static let targetKey = "inbox.target"

    var draft = ""
    /// The message the composer replies to (nil: a new message to the target).
    var replyTo: String?
    /// The session picked for new messages (nil: the Mac's default).
    var target: UUID? = UserDefaults.standard.string(forKey: PhoneInbox.targetKey).flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(target?.uuidString, forKey: Self.targetKey) }
    }
    /// All / Open / Unread, a project, the search text (InboxQuery). Picking another project
    /// (or Show Everything) stops following the current one.
    var filter = InboxFilter() {
        didSet { if followCurrent, filter.project != (currentProject ?? "") { followCurrent = false } }
    }
    static let followKey = "inbox.followCurrentProject"
    static let currentKey = "inbox.currentProject"
    /// "Current Project": the inbox shows the project of the session opened last.
    var followCurrent = UserDefaults.standard.bool(forKey: PhoneInbox.followKey) {
        didSet { UserDefaults.standard.set(followCurrent, forKey: Self.followKey) }
    }
    /// The project of the session opened last (kept across launches).
    var currentProject: String? = UserDefaults.standard.string(forKey: PhoneInbox.currentKey) {
        didSet { UserDefaults.standard.set(currentProject, forKey: Self.currentKey) }
    }
    /// The picker's value for "Current Project".
    static let currentTag = "\u{1}current"

    /// A session was opened: its project is the current one (and shown while following it).
    func sessionOpened(project: String?) {
        guard let project, !project.isEmpty else { return }
        currentProject = project
        if followCurrent { filter.project = project }
    }

    /// The project picker's selection: "Current Project", "" (all) or a project.
    var projectChoice: String {
        get { followCurrent ? Self.currentTag : filter.project }
        set {
            if newValue == Self.currentTag {
                // Before the filter changes, so its didSet doesn't turn it off again.
                followCurrent = true
                filter.project = currentProject ?? ""
            } else {
                followCurrent = false
                filter.project = newValue
            }
        }
    }
    /// iPad: the search field shows (the iPhone pulls it down from the navigation bar).
    var searching = false
    /// "" is every project.
    var projectFilter: String {
        get { filter.project }
        set { filter.project = newValue }
    }
    var scrollRequest: InboxScrollRequest?
    var showRequest: InboxShowRequest?
    /// "Show Your Decisions" (a decision's notification tap).
    var decisionsRequest: InboxShowRequest?
    /// The decision Your Decisions scrolls to and marks (a Portfolio wait's link).
    var decisionFocus: String?
    /// Why the last send didn't go.
    var sendError: String?
    struct PendingSend: Equatable {
        let id: UUID
        let text: String
        let replyTo: String?
    }
    /// Sent, the Mac's answer not in yet.
    var sending: PendingSend?
    /// Messages older than the snapshot's window, loaded with "Earlier Messages".
    var older: [InboxMessage] = []
    var olderCut: Set<String> = []
    /// nil: nothing loaded yet (the snapshot says whether there's more).
    var olderHasMore: Bool?
    var loadingOlder = false
    /// Whole messages (`inboxGet`) by id.
    var full: [String: InboxMessage] = [:]
    var loadingFull: Set<String> = []
    /// Decision answers sent and not in a snapshot yet.
    var decisionSent: [String: String] = [:]
    /// Inbox views on screen (a banner isn't needed for what they show).
    @ObservationIgnored var onScreen = 0
    /// Open messages already seen in a snapshot of this connection (nil: none came yet).
    @ObservationIgnored var known: Set<String>?
    /// The message a notification asked for, until it's loaded.
    @ObservationIgnored var awaitingScroll: String?
    @ObservationIgnored var lastSeenSent: Date = .distantPast
    @ObservationIgnored var lastBadge: Int?

    /// A new connection: the snapshot's window again (no merging across a gap).
    func connectionStarted() {
        older = []
        olderCut = []
        olderHasMore = nil
        loadingOlder = false
        loadingFull = []
        known = nil
        lastSeenSent = .distantPast
        if let sending {
            // The answer won't come over this connection: back into the composer.
            draft = sending.text
            replyTo = sending.replyTo
            sendError = String(localized: "The reply couldn't be sent.")
            self.sending = nil
        }
    }
}

extension RemoteStore {
    /// The inbox, from a Mac that sends it.
    var inbox: RemoteInbox? { snapshot?.supports(RemoteSnapshot.Feature.inbox) == true ? snapshot?.inbox : nil }

    /// The inbox row's / tab's badge: open needs-action messages, read or not (pending decisions
    /// have the Your Decisions row's badge). The app icon keeps `inbox.badge`, everything once.
    var inboxBadge: Int {
        inbox?.inboxBadge(pendingDecisions: decisions?.filter(\.isPending).count ?? 0) ?? 0
    }

    /// Messages in the snapshot and the older pages, oldest first, whole where fetched.
    var inboxMessages: [InboxMessage] {
        guard let inbox else { return [] }
        return RemoteInboxPage.merged(inboxUI.older, inbox.page.messages).map { message in
            guard let full = inboxUI.full[message.id] else { return message }
            // The whole texts, with the snapshot's state (done, read, delivery, new answers).
            var copy = message
            copy.body = full.body
            let known = Set(full.replies.map(\.id))
            let newer = message.replies.filter { !known.contains($0.id) }
            copy.replies = full.replies.map { reply in
                var reply = reply
                if let current = message.replies.first(where: { $0.id == reply.id }) { reply.delivery = current.delivery }
                return reply
            } + newer
            return copy
        }
    }

    /// Decisions as the Mac's inbox shows them: pending, and a week of answered or cancelled ones.
    var inboxDecisions: [OwnerDecision] {
        let current = decisions ?? []
        let ids = Set(current.map(\.id))
        return current + (decisionHistory ?? []).filter { !ids.contains($0.id) }
    }

    /// Message or thread entry ids whose text was cut for the wire (not fetched whole yet).
    var inboxCut: Set<String> {
        guard let inbox else { return [] }
        var ids = Set(inbox.page.cut).union(inboxUI.olderCut)
        for message in inboxUI.full.values {
            ids.remove(message.id)
            for reply in message.replies { ids.remove(reply.id) }
        }
        return ids
    }

    var inboxHasOlder: Bool { inboxUI.olderHasMore ?? inbox?.page.hasMoreBefore ?? false }

    /// Where a new message goes: the picked session, else the Mac's default, else the first.
    var inboxTarget: UUID? {
        guard let inbox else { return nil }
        if let target = inboxUI.target, inbox.targets.contains(target) { return target }
        if let target = inbox.defaultTarget, inbox.targets.contains(target) { return target }
        return inbox.targets.first
    }

    /// "session · project" for a target.
    func inboxTargetName(_ id: UUID) -> String {
        guard let session = snapshot?.session(id) else { return String(localized: "Session") }
        return session.project.isEmpty || session.project == session.name ? session.name : "\(session.name) · \(session.project)"
    }

    func canReply(to message: InboxMessage) -> Bool {
        guard let inbox, message.sessionID != nil else { return false }
        return !inbox.noReply.contains(message.id)
    }

    /// Sends the composer's text: a reply to the quoted message, or a new message to the target.
    /// The draft goes back with the reason if the Mac refuses it.
    func sendInboxDraft() {
        let ui = inboxUI
        let text = ui.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, ui.sending == nil, inbox != nil else { return }
        let request = UUID()
        let sent: Bool
        if let replyTo = ui.replyTo {
            sent = send(.inboxReply(requestID: request, id: replyTo, text: String(text.prefix(OwnerInbox.maxReply))))
        } else if let target = inboxTarget {
            sent = send(.inboxCompose(requestID: request, sessionID: target, text: String(text.prefix(OwnerInbox.maxReply))))
        } else {
            ui.sendError = String(localized: "Choose a Claude session to write to.")
            return
        }
        guard sent else {
            ui.sendError = String(localized: "Not connected to the Mac.")
            return
        }
        ui.sending = PhoneInbox.PendingSend(id: request, text: text, replyTo: ui.replyTo)
        ui.draft = ""
        ui.replyTo = nil
        ui.sendError = nil
        // The owner's own send always shows: the timeline goes to its end.
        ui.scrollRequest = InboxScrollRequest(id: "inbox-bottom")
    }

    func loadOlderInbox() {
        let ui = inboxUI
        guard !ui.loadingOlder, let oldest = inboxMessages.map(\.updatedAt).min() else { return }
        if send(.inboxPageRequest(before: oldest, limit: RemoteInbox.pageLimit)) { ui.loadingOlder = true }
    }

    /// The whole message (its cut body, its older thread entries).
    func loadWholeInboxMessage(_ id: String) {
        guard !inboxUI.loadingFull.contains(id), send(.inboxGet(id: id)) else { return }
        inboxUI.loadingFull.insert(id)
    }

    func setInboxDone(_ id: String, _ done: Bool) {
        guard send(.inboxDone(id: id, done: done)) else { return }
        // An older message isn't in the next snapshot: changed here.
        if let index = inboxUI.older.firstIndex(where: { $0.id == id }) {
            inboxUI.older[index].done = done
            if done { inboxUI.older[index].read = true }
        }
    }

    func setInboxMirror(_ session: UUID, _ on: Bool) { _ = send(.inboxMirror(sessionID: session, on: on)) }

    /// The timeline was at its end on screen: read up to its newest entry (the Mac's read mark).
    func inboxSeen(upTo date: Date?) {
        guard let date, let inbox, date > inbox.seenUntil, date > inboxUI.lastSeenSent else { return }
        if send(.inboxSeen(until: date)) { inboxUI.lastSeenSent = date }
    }

    /// Shows the inbox (a tab, the iPad's inbox view), at `message` when given.
    func openInbox(at message: String? = nil) {
        inboxUI.showRequest = InboxShowRequest()
        guard let message else { return }
        // A filter or a search mustn't hide it.
        inboxUI.filter = InboxFilter()
        inboxUI.searching = false
        if inboxMessages.contains(where: { $0.id == message }) || inboxDecisions.contains(where: { $0.id == message }) {
            inboxUI.scrollRequest = InboxScrollRequest(id: message)
        } else if OwnerInbox.isValidID(message) {
            inboxUI.awaitingScroll = message
            // Not connected yet (a notification launched the app): asked for once connected.
            loadWholeInboxMessage(message)
        }
    }

    /// `.inboxPage`, `.inboxMessage`, `.inboxResult` from the Mac.
    func inboxArrived(_ message: RemoteMessage) {
        let ui = inboxUI
        switch message {
        case .inboxPage(_, let page):
            ui.loadingOlder = false
            ui.older = RemoteInboxPage.merged(ui.older, page.messages)
            ui.olderCut.formUnion(page.cut)
            ui.olderHasMore = page.hasMoreBefore
        case .inboxMessage(let id, let whole):
            ui.loadingFull.remove(id)
            guard let whole else { return }
            ui.full[id] = whole
            // Not in the window or the pages: kept as an older one so it shows.
            if !inboxMessages.contains(where: { $0.id == id }) { ui.older = RemoteInboxPage.merged(ui.older, [whole]) }
            if ui.awaitingScroll == id {
                ui.awaitingScroll = nil
                ui.scrollRequest = InboxScrollRequest(id: id)
            }
        case .inboxResult(let request, _, let error):
            guard let pending = ui.sending, pending.id == request else { return }
            ui.sending = nil
            if let error {
                if ui.draft.isEmpty {
                    ui.draft = pending.text
                    ui.replyTo = pending.replyTo
                }
                ui.sendError = error
            }
        default:
            break
        }
    }

    /// Every snapshot: a banner for a needs-action message that came while connected (the Mac
    /// pushes the ones that come while not), notifications of what's done or read go, the app
    /// icon shows the Mac's badge.
    func inboxSnapshotArrived(_ snapshot: RemoteSnapshot) {
        let ui = inboxUI
        // Answered decisions leave the "sending" state (Your Decisions and the inbox share it),
        // also from a Mac without the inbox.
        let pending = Set((snapshot.decisions ?? []).filter(\.isPending).map(\.id))
        if !ui.decisionSent.isEmpty { ui.decisionSent = ui.decisionSent.filter { pending.contains($0.key) } }
        guard snapshot.supports(RemoteSnapshot.Feature.inbox), let inbox = snapshot.inbox else { return }
        let messages = inbox.page.messages
        let open = messages.filter { $0.isOpen && !$0.read && ($0.kind == .post || $0.kind == .ask) }
        if let known = ui.known, ui.onScreen == 0 || !isActiveInFront {
            for message in open where !known.contains(message.id) {
                LocalAlerts.postInbox(message, hostName: snapshot.hostName)
            }
        }
        ui.known = (ui.known ?? []).union(open.map(\.id))
        let gone = messages.filter { $0.needsAction && ($0.done || $0.read) }.map { "inbox-\($0.id)" }
        if !gone.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone) }
        if ui.lastBadge != inbox.badge {
            ui.lastBadge = inbox.badge
            UNUserNotificationCenter.current().setBadgeCount(inbox.badge)
        }
        // A notification's message, now that the Mac is there to ask.
        if let awaiting = ui.awaitingScroll, !ui.loadingFull.contains(awaiting) {
            if inboxMessages.contains(where: { $0.id == awaiting }) {
                ui.awaitingScroll = nil
                ui.scrollRequest = InboxScrollRequest(id: awaiting)
            } else {
                loadWholeInboxMessage(awaiting)
            }
        }
    }

    /// Every timeline entry (not filtered).
    func inboxAllEntries() -> [InboxTimelineEntry] {
        InboxTimeline.entries(messages: inboxMessages, decisions: inboxDecisions)
    }

    /// Timeline entries narrowed by the filter and the search.
    func inboxEntries() -> [InboxTimelineEntry] {
        InboxQuery.apply(inboxUI.filter, to: inboxAllEntries(), seenUntil: inbox?.seenUntil ?? .distantPast)
    }

    /// Projects with something in the inbox (the filter's menu).
    var inboxProjects: [String] {
        InboxQuery.projects(messages: inboxMessages, decisions: inboxDecisions)
    }
}

extension LocalAlerts {
    /// A needs-action inbox message while the app is open (same id as the Mac's push: one
    /// replaces the other).
    static func postInbox(_ message: InboxMessage, hostName: String) {
        let content = UNMutableNotificationContent()
        content.title = message.project.isEmpty ? String(localized: "Owner Inbox") : String(localized: "Owner Inbox — \(message.project)")
        content.subtitle = message.title
        content.body = String(message.body.prefix(300))
        content.sound = .default
        content.userInfo = ["inbox": message.id]
        content.threadIdentifier = "inbox"
        // The Mac's push for it may be here already (it went out while this phone counted as
        // away, then the connection came back): one notification per message, not two.
        let center = UNUserNotificationCenter.current()
        let id = message.id
        let request = UNNotificationRequest(identifier: "inbox-\(id)", content: content, trigger: nil)
        Task {
            let delivered = await center.deliveredNotifications()
            guard !delivered.contains(where: { $0.request.content.userInfo["inbox"] as? String == id }) else { return }
            try? await center.add(request)
        }
    }
}

// MARK: Composer

/// The bottom of the inbox: who it goes to (or the quoted message), the text, Send.
struct InboxComposerPhone: View {
    @Environment(RemoteStore.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        let ui = store.inboxUI
        VStack(alignment: .leading, spacing: 6) {
            if let id = ui.replyTo, let message = store.inboxMessages.first(where: { $0.id == id }) {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").foregroundStyle(.secondary)
                    Text("Replying to \(message.session.isEmpty ? message.project : message.session): \(message.title)")
                        .font(.footnote).lineLimit(1)
                    Spacer()
                    Button { ui.replyTo = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Cancel the reply"))
                }
            } else {
                targetPicker
            }
            if let error = ui.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(ui.replyTo == nil ? String(localized: "Write to the session…") : String(localized: "Your reply…"),
                          text: Binding(get: { ui.draft }, set: { ui.draft = $0 }), axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .focused($focused)
                Button { store.sendInboxDraft() } label: {
                    if ui.sending != nil {
                        ProgressView().frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ui.sending != nil
                          || store.connection != .connected || (ui.replyTo == nil && store.inboxTarget == nil))
                .accessibilityLabel(Text("Send"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .onChange(of: ui.replyTo) { _, value in if value != nil { focused = true } }
    }

    private var targetPicker: some View {
        let targets = (store.inbox?.targets ?? []).filter { store.snapshot?.session($0) != nil }
        let current = store.inboxTarget
        return HStack(spacing: 6) {
            Text("To").font(.footnote).foregroundStyle(.secondary)
            Menu {
                Picker("To", selection: Binding(get: { current }, set: { store.inboxUI.target = $0 })) {
                    ForEach(targets, id: \.self) { id in
                        Text(store.inboxTargetName(id)).tag(UUID?.some(id))
                    }
                }
                if let current {
                    Divider()
                    let mirrored = store.inbox?.mirrored.contains(current) == true
                    Button { store.setInboxMirror(current, !mirrored) } label: {
                        Label("Mirror Replies to Owner Inbox", systemImage: mirrored ? "checkmark.circle.fill" : "circle")
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(current.map { store.inboxTargetName($0) } ?? String(localized: "Choose a Claude session to write to."))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .font(.footnote.weight(.semibold))
            }
            if let current, store.inbox?.mirrored.contains(current) == true {
                Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Mirror Replies to Owner Inbox"))
            }
            Spacer()
        }
    }
}

// MARK: Navigation

/// The session list's row (iPad): the Owner Inbox with what waits on the owner; a tap shows it.
struct InboxRow: View {
    @Environment(RemoteStore.self) private var store
    let inbox: RemoteInbox

    var body: some View {
        let badge = store.inboxBadge
        NavigationLink(value: MacScreen.inbox) {
            Label {
                HStack {
                    Text("Owner Inbox").listFont(.body)
                    Spacer(minLength: 4)
                    if badge > 0 {
                        Text("\(badge)").listFont(.caption, weight: .bold, monospacedDigit: true)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.orange, in: Capsule())
                    } else if inbox.unread > 0 {
                        Text("\(inbox.unread) new").listFont(.caption).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: badge > 0 ? "tray.full" : "tray").symbolRenderingMode(.hierarchical)
                    .foregroundStyle(badge > 0 ? Color.orange : Color.secondary)
            }
        }
        .tag(MacScreen.inbox)
    }
}

/// iPad's Sessions | Inbox | Both.
struct InboxPadModePicker: View {
    @Binding var mode: InboxPadMode
    let badge: Int

    var body: some View {
        Picker("View", selection: $mode) {
            ForEach(InboxPadMode.allCases) { mode in
                Label(mode == .inbox && badge > 0 ? "\(mode.title) (\(badge))" : mode.title, systemImage: mode.symbol).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .frame(width: 150)
        .accessibilityLabel(Text("View"))
    }
}

/// iPad's Both: the inbox and the session side by side, the divider dragged to resize.
struct InboxSplit<Detail: View>: View {
    @AppStorage(InboxPadMode.splitKey) private var fraction = 0.42
    @State private var dragStart: Double?
    @ViewBuilder let detail: () -> Detail
    private let minWidth: CGFloat = 300

    var body: some View {
        GeometryReader { geo in
            let total = max(geo.size.width, 1)
            let width = min(max(minWidth, total * fraction), max(minWidth, total - minWidth))
            HStack(spacing: 0) {
                InboxScreen(barHeader: false).frame(width: width)
                Rectangle().fill(Color(.separator)).frame(width: 1)
                    .overlay {
                        Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 5, height: 44)
                    }
                    .frame(width: 12)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                        let start = dragStart ?? Double(width)
                        if dragStart == nil { dragStart = start }
                        let next = min(max(Double(minWidth), start + value.translation.width), Double(total - minWidth))
                        fraction = next / Double(total)
                    }.onEnded { _ in dragStart = nil })
                    .hoverEffect(.highlight)
                    .accessibilityLabel(Text("Resize"))
                detail().frame(maxWidth: .infinity)
            }
        }
    }
}
