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
    /// "" is every project.
    var projectFilter = ""
    var scrollRequest: InboxScrollRequest?
    var showRequest: InboxShowRequest?
    /// "Show Your Decisions" (a decision's notification tap).
    var decisionsRequest: InboxShowRequest?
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

    /// The inbox row's / tab's badge: unread needs-action messages (pending decisions have the
    /// Your Decisions row's badge). The app icon keeps `inbox.badge`, which counts both.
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
        // A filter mustn't hide it.
        inboxUI.projectFilter = ""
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

    /// Timeline entries, filtered by the project picked.
    func inboxEntries() -> [InboxTimelineEntry] {
        InboxTimeline.entries(messages: inboxMessages, decisions: inboxDecisions,
                              project: inboxUI.projectFilter.isEmpty ? nil : inboxUI.projectFilter)
    }

    /// Projects with something in the inbox (the filter's menu).
    var inboxProjects: [String] {
        Array(Set(inboxMessages.map(\.project) + inboxDecisions.map(\.project))).filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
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
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "inbox-\(message.id)", content: content, trigger: nil))
    }
}

// MARK: The conversation

/// The Owner Inbox as one conversation: sessions' messages on the left, the owner's on the right,
/// decisions with their options, a composer at the bottom.
struct InboxScreen: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ConversationTextSize.key) private var textSize = ConversationTextSize.standard
    /// iPhone: title and buttons in the navigation bar; iPad: a header of its own (it shares the
    /// detail column with a session in Both).
    var barHeader = true
    @State private var atBottom = true
    /// The last entry while the timeline was at its end: a new one arriving after it follows the
    /// end (the content grows before the new id is seen, so `atBottom` is already false then).
    @State private var bottomEntry: String?
    @State private var newBelow = false
    @State private var focused: String?

    var body: some View {
        let ui = store.inboxUI
        let entries = store.inboxEntries()
        let open = entries.filter(\.isOpen).count
        VStack(spacing: 0) {
            if !barHeader {
                header(entries, open: open)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if store.inboxHasOlder {
                            Button {
                                store.loadOlderInbox()
                            } label: {
                                if ui.loadingOlder {
                                    ProgressView().frame(maxWidth: .infinity)
                                } else {
                                    Label("Earlier Messages", systemImage: "arrow.up.circle").frame(maxWidth: .infinity)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.connection != .connected)
                        }
                        if entries.isEmpty { emptyState }
                        ForEach(entries) { entry in
                            InboxBubblePhone(entry: entry, focused: focused == entry.id)
                                .id(entry.id)
                        }
                        Color.clear.frame(height: 1).id("inbox-bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 80
                } action: { _, bottom in
                    atBottom = bottom
                    if bottom { newBelow = false; bottomEntry = entries.last?.id; markSeen(entries) }
                }
                // The last entry, not the count: older pages come in at the top.
                .onChange(of: entries.last?.id) { old, new in
                    guard old != nil, new != nil, new != old else { return }
                    if atBottom || bottomEntry == old || bottomEntry == new || entries.last?.isOwner == true {
                        bottomEntry = new
                        withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        markSeen(entries)
                    } else {
                        newBelow = true
                    }
                }
                .onChange(of: ui.scrollRequest) { _, request in
                    guard let request else { return }
                    scroll(to: request, proxy: proxy)
                }
                .onAppear {
                    ui.onScreen += 1
                    bottomEntry = entries.last?.id
                    if let request = ui.scrollRequest {
                        DispatchQueue.main.async { scroll(to: request, proxy: proxy) }
                    } else {
                        // Bubbles size themselves after the first pass: settle at the end.
                        DispatchQueue.main.async { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                    }
                    markSeen(entries)
                }
                .onDisappear { ui.onScreen -= 1 }
                .onChange(of: scenePhase) { markSeen(entries) }
                .onChange(of: store.inbox?.seenUntil) { markSeen(entries) }
                .overlay(alignment: .bottom) {
                    if newBelow {
                        Button {
                            withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        } label: {
                            Label("New messages", systemImage: "arrow.down").font(.callout.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.4)))
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            Divider()
            InboxComposerPhone()
        }
        .dynamicTypeSize(ConversationTextSize.size(textSize))
        .environment(\.listFontScale, ConversationTextSize.listScale(textSize))
        .background(Color(.systemBackground))
        .navigationTitle(barHeader ? String(localized: "Owner Inbox") : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if barHeader {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    nextOpenButton(entries, open: open)
                    projectMenu
                }
            }
        }
    }

    private func scroll(to request: InboxScrollRequest, proxy: ScrollViewProxy) {
        // Taken: showing the inbox again later starts at its end, not here.
        if store.inboxUI.scrollRequest == request { store.inboxUI.scrollRequest = nil }
        if request.id == "inbox-bottom" {
            withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
            return
        }
        focused = request.id
        withAnimation(.snappy) { proxy.scrollTo(request.id, anchor: .center) }
    }

    /// Read up to the newest entry shown: only on screen, in front, at the end of the timeline.
    private func markSeen(_ entries: [InboxTimelineEntry]) {
        guard atBottom, scenePhase == .active else { return }
        store.inboxSeen(upTo: entries.map(\.date).max())
    }

    private func header(_ entries: [InboxTimelineEntry], open: Int) -> some View {
        HStack(spacing: 10) {
            Text("Owner Inbox").font(.headline)
            if open > 0 { openChip(open) }
            Spacer()
            nextOpenButton(entries, open: open)
            projectMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func openChip(_ open: Int) -> some View {
        Text("\(open) open").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Color.orange.opacity(0.12), in: Capsule())
    }

    private func nextOpenButton(_ entries: [InboxTimelineEntry], open: Int) -> some View {
        Button {
            if let next = InboxTimeline.nextOpen(after: focused, in: entries) {
                store.inboxUI.scrollRequest = InboxScrollRequest(id: next.id)
            }
        } label: {
            Label("Next Open", systemImage: "arrow.down.to.line")
                .labelStyle(.iconOnly)
                .overlay(alignment: .topTrailing) {
                    if open > 0 {
                        Text("\(open)").font(.system(size: 10, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.orange, in: Capsule())
                            .offset(x: 10, y: -8)
                    }
                }
        }
        .disabled(open == 0)
        .accessibilityLabel(Text("Next Open"))
    }

    private var projectMenu: some View {
        let ui = store.inboxUI
        return Menu {
            Picker("Project", selection: Binding(get: { ui.projectFilter }, set: { ui.projectFilter = $0 })) {
                Text("All Projects").tag("")
                ForEach(store.inboxProjects, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            Image(systemName: ui.projectFilter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(Text("Project"))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(.tertiary)
            Text("Nothing here yet").font(.headline)
            Text("Sessions write here with claudedeck inbox post, notify and ask; decisions show up too. Write to a session below.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

// MARK: Bubbles

/// One entry of the conversation.
struct InboxBubblePhone: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.sceneID) private var sceneID
    let entry: InboxTimelineEntry
    let focused: Bool

    var body: some View {
        switch entry {
        case .decision(let decision):
            decisionBubble(decision)
        case .message(let message):
            bubble(owner: message.isFromOwner, message: message) { messageContent(message) }
        case .reply(let message, let reply):
            bubble(owner: reply.from == .owner, message: message) { replyContent(message, reply) }
        }
    }

    private func bubble<Content: View>(owner: Bool, message: InboxMessage, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if owner { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 6) {
                content()
                if !owner { actions(message) }
            }
            .padding(11)
            .background(owner ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    // The open marker is on the message itself, not on its thread.
                    .strokeBorder(focused ? Color.accentColor : (entry.isOpen ? Color.orange.opacity(0.6) : .clear), lineWidth: focused ? 2 : 1)
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contextMenu { menu(message) }
            .frame(maxWidth: 680, alignment: owner ? .trailing : .leading)
            if !owner { Spacer(minLength: 36) }
        }
        .frame(maxWidth: .infinity)
    }

    private func header(_ message: InboxMessage, owner: Bool, at date: Date) -> some View {
        HStack(spacing: 6) {
            if owner {
                Text("You → \(message.session)").listFont(.caption, weight: .semibold)
            } else if let id = message.sessionID, store.snapshot?.session(id) != nil {
                Button { store.open(id, in: sceneID) } label: {
                    Text(message.session.isEmpty ? message.project : message.session).listFont(.caption, weight: .semibold)
                }
                .buttonStyle(.borderless)
            } else {
                Text(message.session.isEmpty ? message.project : message.session).listFont(.caption, weight: .semibold)
            }
            if !message.project.isEmpty, message.project != message.session {
                Text(message.project).listFont(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if !Calendar.current.isDateInToday(date) {
                Text(date, format: .dateTime.month(.abbreviated).day()).listFont(.caption2).foregroundStyle(.tertiary)
            }
            Text(date, format: .dateTime.hour().minute()).listFont(.caption2).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func messageContent(_ message: InboxMessage) -> some View {
        header(message, owner: message.isFromOwner, at: message.createdAt)
        let flags = message.needsAction || message.done || message.kind == .ask || message.kind == .mirror || message.ref != nil
        if flags {
            HStack(spacing: 6) {
                if message.needsAction {
                    Label(message.done ? "Done" : "Needs action", systemImage: message.done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .listFont(.caption2, weight: .semibold)
                        .foregroundStyle(message.done ? Color.green : Color.orange)
                } else if message.done {
                    Label("Done", systemImage: "checkmark.circle.fill").listFont(.caption2, weight: .semibold).foregroundStyle(.green)
                }
                if message.kind == .ask { Text("Question").listFont(.caption2).foregroundStyle(.secondary) }
                if message.kind == .mirror { Text("Answer").listFont(.caption2).foregroundStyle(.secondary) }
                if let ref = message.ref {
                    Button(ref) { store.inboxUI.scrollRequest = InboxScrollRequest(id: ref) }
                        .buttonStyle(.borderless)
                        .listFont(.caption2, design: .monospaced)
                }
            }
        }
        if message.isFromOwner {
            MarkdownView(text: message.body)
            if let delivery = message.delivery { deliveryLine(delivery) }
        } else {
            // A mirrored answer's title is its own first line: the body says it.
            if message.kind != .mirror || message.body.isEmpty {
                Text(message.title).listFont(.body, weight: .semibold).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !message.body.isEmpty { MarkdownView(text: message.body) }
        }
        if store.inboxCut.contains(message.id) { wholeButton(message.id) }
    }

    @ViewBuilder
    private func replyContent(_ message: InboxMessage, _ reply: InboxReply) -> some View {
        if reply.from == .owner {
            header(message, owner: true, at: reply.at)
            quote(message.title)
            MarkdownView(text: reply.text)
            if let delivery = reply.delivery { deliveryLine(delivery) }
        } else {
            header(message, owner: false, at: reply.at)
            let answered = reply.answers.flatMap { id in message.replies.first { $0.id == id }?.text } ?? (message.isFromOwner ? message.body : message.title)
            quote(answered)
            MarkdownView(text: reply.text)
        }
        if store.inboxCut.contains(reply.id) { wholeButton(message.id) }
    }

    private func wholeButton(_ id: String) -> some View {
        Button {
            store.loadWholeInboxMessage(id)
        } label: {
            if store.inboxUI.loadingFull.contains(id) {
                ProgressView().controlSize(.small)
            } else {
                Label("Show All", systemImage: "text.append").listFont(.caption, weight: .semibold)
            }
        }
        .buttonStyle(.borderless)
        .disabled(store.connection != .connected)
    }

    /// A small quote of what this answers.
    private func quote(_ text: String) -> some View {
        Text(OwnerInbox.oneLine(text))
            .listFont(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.leading, 8)
            .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 2) }
    }

    private func deliveryLine(_ delivery: String) -> some View {
        let text: String = switch delivery {
        case "queued": String(localized: "Queued for the session")
        case "delivered": String(localized: "Delivered")
        case "resumed": String(localized: "The stopped session resumes with it")
        case "resume_queued": String(localized: "The session resumes with it once there's room")
        case "terminal": String(localized: "Not sent: a plain terminal")
        default: String(localized: "Not delivered: the session is gone")
        }
        return Label(text, systemImage: delivery == "delivered" ? "checkmark" : delivery == "queued" ? "clock" : "info.circle")
            .labelStyle(.titleAndIcon)
            .listFont(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Under a session's bubble: Reply, and Mark Done while it waits on the owner.
    @ViewBuilder
    private func actions(_ message: InboxMessage) -> some View {
        let canReply = store.canReply(to: message)
        let canFinish: Bool = if case .message = entry { message.needsAction && !message.done } else { false }
        if canReply || canFinish {
            HStack(spacing: 8) {
                if canReply {
                    Button { reply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                }
                if canFinish {
                    Button { store.setInboxDone(message.id, true) } label: { Label("Mark Done", systemImage: "checkmark") }
                }
            }
            .listFont(.caption, weight: .semibold)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.connection != .connected)
        }
    }

    @ViewBuilder
    private func menu(_ message: InboxMessage) -> some View {
        if store.canReply(to: message) {
            Button { reply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        Button { store.setInboxDone(message.id, !message.done) } label: {
            Label(message.done ? "Mark Not Done" : "Mark Done", systemImage: message.done ? "arrow.uturn.backward" : "checkmark")
        }
        Divider()
        Button { UIPasteboard.general.string = copyText(message) } label: { Label("Copy Text", systemImage: "doc.on.doc") }
        Button { UIPasteboard.general.string = message.id } label: { Label("Copy ID (\(message.id))", systemImage: "number") }
        if store.inboxCut.contains(message.id) || message.replies.contains(where: { store.inboxCut.contains($0.id) }) {
            Button { store.loadWholeInboxMessage(message.id) } label: { Label("Show All", systemImage: "text.append") }
        }
        if let id = message.sessionID, store.snapshot?.session(id) != nil {
            Button { store.open(id, in: sceneID) } label: { Label("Show Session", systemImage: "terminal") }
            if store.inbox?.targets.contains(id) == true {
                let mirrored = store.inbox?.mirrored.contains(id) == true
                Button { store.setInboxMirror(id, !mirrored) } label: {
                    Label("Mirror Replies to Owner Inbox", systemImage: mirrored ? "checkmark.circle.fill" : "circle")
                }
            }
        }
    }

    private func copyText(_ message: InboxMessage) -> String {
        if case .reply(_, let reply) = entry { return reply.text }
        return message.body.isEmpty ? message.title : message.body
    }

    private func reply(_ message: InboxMessage) {
        store.inboxUI.replyTo = message.id
        store.inboxUI.sendError = nil
    }

    @ViewBuilder
    private func decisionBubble(_ decision: OwnerDecision) -> some View {
        HStack(spacing: 0) {
            Group {
                switch decision.status {
                case .pending:
                    DecisionCardPhone(decision: decision, sending: store.inboxUI.decisionSent[decision.id]) { answer in
                        store.answerDecision(decision.id, answer: answer)
                    }
                case .answered: AnsweredDecisionPhoneRow(decision: decision)
                case .cancelled: CancelledDecisionPhoneRow(decision: decision)
                }
            }
            .padding(11)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(focused ? Color.accentColor : (decision.isPending ? Color.orange.opacity(0.6) : .clear), lineWidth: focused ? 2 : 1)
            }
            .frame(maxWidth: 680, alignment: .leading)
            Spacer(minLength: 36)
        }
        .frame(maxWidth: .infinity)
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
