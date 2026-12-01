import AppKit
import ClaudeDeckCore
import SwiftUI

/// What the main window shows: the sessions (terminals and tabs), the Owner Inbox
/// conversation, or both side by side.
enum MainMode: String, CaseIterable, Identifiable {
    case sessions, inbox, both
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: String(localized: "Sessions")
        case .inbox: String(localized: "Inbox")
        case .both: String(localized: "Both")
        }
    }
}

/// Settings › General › Open on.
enum InboxOpenOn: String, CaseIterable, Identifiable {
    case lastUsed, sessions, inbox
    var id: String { rawValue }
    static let key = "inbox.openOn"

    var title: String {
        switch self {
        case .lastUsed: String(localized: "Last Used")
        case .sessions: String(localized: "Sessions")
        case .inbox: String(localized: "Owner Inbox")
        }
    }
}

/// "Scroll to this bubble" (a notification, Next open); the nonce makes the same id scroll again.
struct InboxScrollRequest: Equatable {
    let id: String
    let nonce = UUID()
}

/// What every inbox view shares: the main window's mode, the draft, the message being replied
/// to, the target, the project filter. One instance (AppModel.inboxUI), so the main window and
/// the separate window are the same inbox and a send happens once.
@MainActor
@Observable
final class OwnerInboxUIState {
    static let modeKey = "inbox.mainMode"
    static let splitKey = "inbox.splitFraction"
    static let targetKey = "inbox.lastTarget"

    var mainMode: MainMode {
        didSet { UserDefaults.windowState.set(mainMode.rawValue, forKey: Self.modeKey) }
    }
    /// The inbox's share of the width in Both mode.
    var splitFraction: Double {
        didSet { UserDefaults.windowState.set(splitFraction, forKey: Self.splitKey) }
    }
    var draft = ""
    /// The message the composer replies to (nil: a new message to `target`).
    var replyTo: String?
    /// The session a new message goes to (nil: the default).
    var target: UUID?
    /// The last session written to (the default when no coordinator session exists).
    var lastTarget: UUID? {
        didSet { UserDefaults.windowState.set(lastTarget?.uuidString, forKey: Self.targetKey) }
    }
    /// "" is every project.
    var projectFilter = ""
    var scrollRequest: InboxScrollRequest?
    /// The Decisions tab: the decision to scroll to and highlight (a notification's).
    var decisionFocus: InboxScrollRequest?
    /// Why the last send didn't go (shown above the composer).
    var sendError: String?

    init() {
        let defaults = UserDefaults.windowState
        let last = MainMode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .sessions
        switch InboxOpenOn(rawValue: defaults.string(forKey: InboxOpenOn.key) ?? "") ?? .lastUsed {
        case .lastUsed: mainMode = last
        case .sessions: mainMode = .sessions
        case .inbox: mainMode = .inbox
        }
        let fraction = defaults.double(forKey: Self.splitKey)
        splitFraction = fraction > 0.15 && fraction < 0.85 ? fraction : 0.42
        lastTarget = defaults.string(forKey: Self.targetKey).flatMap(UUID.init(uuidString:))
    }

    /// ⌘⇧I: the inbox, or back to the sessions.
    func toggle() {
        mainMode = mainMode == .sessions ? .inbox : .sessions
    }
}

extension AppModel {
    /// Where a new message goes by default: the coordinator project's first Claude session,
    /// else the last one written to, else the selected one.
    var defaultInboxTarget: UUID? {
        let claude = deck.sessions.filter { $0.kind == .claude }
        if let coordinator = claude.first(where: { deck.project($0.projectID)?.isCoordinator == true }) { return coordinator.id }
        if let last = inboxUI.lastTarget, claude.contains(where: { $0.id == last }) { return last }
        if let selected = selectedSessionID, claude.contains(where: { $0.id == selected }) { return selected }
        return claude.first?.id
    }

    var inboxTarget: UUID? {
        if let target = inboxUI.target, deck.session(target)?.kind == .claude { return target }
        return defaultInboxTarget
    }

    /// Sends the composer's text: a reply to the quoted message, or a new message to the target.
    /// The draft is taken first, so two inbox views can't send it twice.
    func sendInboxDraft() {
        let text = inboxUI.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let replyTo = inboxUI.replyTo
        inboxUI.draft = ""
        inboxUI.replyTo = nil
        inboxUI.sendError = nil
        if let replyTo {
            if !replyToInbox(replyTo, text: text) {
                inboxUI.draft = text
                inboxUI.replyTo = replyTo
                inboxUI.sendError = inbox.message(replyTo).flatMap(inboxReplyBlocker) ?? String(localized: "The reply couldn't be sent.")
            }
            return
        }
        guard let target = inboxTarget, composeInbox(to: target, text: text) != nil else {
            inboxUI.draft = text
            inboxUI.sendError = String(localized: "Choose a Claude session to write to.")
            return
        }
        inboxUI.lastTarget = target
    }

    /// The Owner Inbox's own badge (sidebar row, Inbox segment): needs-action messages not read
    /// yet. Pending decisions have the Decisions row's badge.
    var inboxBadgeCount: Int { inbox.unreadOpenCount }
    /// Everything waiting on the owner (the phone's app icon, pushes, older phones' inbox
    /// badge): unread needs-action messages and pending decisions.
    var ownerWaitingCount: Int { inbox.unreadOpenCount + decisions.pendingCount }
}

// MARK: The conversation

/// The Owner Inbox as one conversation: sessions' messages on the left, the owner's on the
/// right, decisions with their options, a composer at the bottom.
struct OwnerInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var activeState
    @AppStorage("inbox.fontSize", store: .windowState) private var size = 13.0
    /// On screen (the main window keeps it, hidden, while it shows the sessions: its scroll
    /// position stays). Hidden, nothing is marked read.
    var visible = true
    @State private var atBottom = true
    @State private var newBelow = false
    @State private var focused: String?

    var body: some View {
        let ui = model.inboxUI
        let entries = InboxTimeline.entries(messages: model.inbox.messages, decisions: model.decisions.decisions,
                                            project: ui.projectFilter.isEmpty ? nil : ui.projectFilter)
        VStack(spacing: 0) {
            header(entries)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if entries.isEmpty { emptyState }
                        ForEach(entries) { entry in
                            InboxBubble(entry: entry, size: size, focused: focused == entry.id)
                                .id(entry.id)
                        }
                        Color.clear.frame(height: 1).id("inbox-bottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 120
                } action: { _, bottom in
                    atBottom = bottom
                    if bottom { newBelow = false; markSeen() }
                }
                .onChange(of: entries.count) { old, new in
                    guard new > old else { return }
                    // The owner's own send always shows.
                    if atBottom || entries.last?.isOwner == true {
                        withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        markSeen()
                    } else {
                        newBelow = true
                    }
                }
                .onChange(of: ui.scrollRequest) { _, request in
                    guard let request else { return }
                    focused = request.id
                    withAnimation(.snappy) { proxy.scrollTo(request.id, anchor: .center) }
                }
                .onAppear {
                    if let request = ui.scrollRequest {
                        focused = request.id
                        DispatchQueue.main.async { proxy.scrollTo(request.id, anchor: .center) }
                    } else {
                        // Bubbles size themselves after the first pass: settle at the end.
                        DispatchQueue.main.async { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                    }
                    markSeen()
                }
                .onChange(of: activeState) { markSeen() }
                .onChange(of: visible) { markSeen() }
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
            InboxComposer(size: size)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Read up to now: only while it's on screen in an active window, at the end of the timeline.
    private func markSeen() {
        guard visible, atBottom, activeState != .inactive else { return }
        model.inboxSeen()
    }

    private func header(_ entries: [InboxTimelineEntry]) -> some View {
        let ui = model.inboxUI
        let open = entries.filter(\.isOpen).count
        let projects = Array(Set(model.inbox.messages.map(\.project) + model.decisions.decisions.map(\.project)))
            .filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return HStack(spacing: 10) {
            Text("Owner Inbox").font(.headline)
            if open > 0 {
                Text("\(open) open").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }
            Spacer()
            Button {
                if let next = InboxTimeline.nextOpen(after: focused, in: entries) {
                    ui.scrollRequest = InboxScrollRequest(id: next.id)
                }
            } label: {
                Label("Next Open", systemImage: "arrow.down.to.line")
            }
            .disabled(open == 0)
            .help("Jump to the next message or decision waiting on you")
            Picker("Project", selection: Binding(get: { ui.projectFilter }, set: { ui.projectFilter = $0 })) {
                Text("All Projects").tag("")
                ForEach(projects, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 180)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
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
struct InboxBubble: View {
    @Environment(AppModel.self) private var model
    let entry: InboxTimelineEntry
    let size: Double
    let focused: Bool
    @State private var hovering = false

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
            if owner { Spacer(minLength: 80) }
            VStack(alignment: .leading, spacing: 6) { content() }
                .padding(12)
                .background(owner ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        // The open marker is on the message itself, not on its thread.
                        .strokeBorder(focused ? Color.accentColor : (entry.isOpen ? Color.orange.opacity(0.5) : .clear), lineWidth: focused ? 2 : 1)
                }
                .overlay(alignment: owner ? .topLeading : .topTrailing) {
                    if hovering { actions(message).padding(6) }
                }
                .onHover { hovering = $0 }
                .contextMenu { menu(message) }
                .frame(maxWidth: 760, alignment: owner ? .trailing : .leading)
            if !owner { Spacer(minLength: 80) }
        }
        .frame(maxWidth: .infinity)
    }

    private func header(_ message: InboxMessage, owner: Bool, at date: Date) -> some View {
        HStack(spacing: 6) {
            if owner {
                Text("You → \(message.session)").font(.system(size: size * 0.8, weight: .semibold))
            } else {
                Button { if let id = message.sessionID { model.revealInSidebar(id) } } label: {
                    Text(message.session.isEmpty ? message.project : message.session).font(.system(size: size * 0.8, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Show this session")
            }
            if !message.project.isEmpty, message.project != message.session {
                Text(message.project).font(.system(size: size * 0.75)).foregroundStyle(.secondary)
            }
            Text(date, format: .dateTime.hour().minute()).font(.system(size: size * 0.75)).foregroundStyle(.tertiary)
            if !Calendar.current.isDateInToday(date) {
                Text(date, format: .dateTime.month(.abbreviated).day()).font(.system(size: size * 0.75)).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func messageContent(_ message: InboxMessage) -> some View {
        header(message, owner: message.isFromOwner, at: message.createdAt)
        HStack(spacing: 6) {
            if message.needsAction {
                Label(message.done ? "Done" : "Needs action", systemImage: message.done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: size * 0.75, weight: .semibold))
                    .foregroundStyle(message.done ? Color.green : Color.orange)
            } else if message.done {
                Label("Done", systemImage: "checkmark.circle.fill").font(.system(size: size * 0.75, weight: .semibold)).foregroundStyle(.green)
            }
            if message.kind == .ask { Text("Question").font(.system(size: size * 0.75)).foregroundStyle(.secondary) }
            if message.kind == .mirror { Text("Answer").font(.system(size: size * 0.75)).foregroundStyle(.secondary) }
            if let ref = message.ref {
                Button(ref) {
                    model.inboxUI.scrollRequest = InboxScrollRequest(id: ref)
                }
                .buttonStyle(.link)
                .font(.system(size: size * 0.75, design: .monospaced))
                .help("Show what it refers to")
            }
        }
        if message.isFromOwner {
            SkillMarkdownView(markdown: message.body, chat: true).font(.system(size: size))
            if let delivery = message.delivery { deliveryLine(delivery) }
        } else {
            // A mirrored answer's title is its own first line: the body says it.
            if message.kind != .mirror || message.body.isEmpty {
                Text(message.title).font(.system(size: size, weight: .semibold)).textSelection(.enabled)
            }
            if !message.body.isEmpty {
                SkillMarkdownView(markdown: message.body, chat: true).font(.system(size: size * 0.95))
            }
            if let blocker = model.inboxReplyBlocker(message), message.sessionID != nil, model.deck.session(message.sessionID!) == nil {
                Text(blocker).font(.system(size: size * 0.75)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func replyContent(_ message: InboxMessage, _ reply: InboxReply) -> some View {
        if reply.from == .owner {
            header(message, owner: true, at: reply.at)
            quote(message.title)
            SkillMarkdownView(markdown: reply.text, chat: true).font(.system(size: size))
            if let delivery = reply.delivery { deliveryLine(delivery) }
        } else {
            header(message, owner: false, at: reply.at)
            let answered = reply.answers.flatMap { id in message.replies.first { $0.id == id }?.text } ?? (message.isFromOwner ? message.body : message.title)
            quote(answered)
            SkillMarkdownView(markdown: reply.text, chat: true).font(.system(size: size * 0.95))
        }
    }

    /// A small quote of what this answers.
    private func quote(_ text: String) -> some View {
        Text(OwnerInbox.oneLine(text))
            .font(.system(size: size * 0.78))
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
        return Text(text).font(.system(size: size * 0.72)).foregroundStyle(.secondary)
    }

    private func actions(_ message: InboxMessage) -> some View {
        HStack(spacing: 4) {
            if model.inboxReplyBlocker(message) == nil {
                Button { reply(message) } label: { Image(systemName: "arrowshape.turn.up.left") }
                    .help("Reply")
            }
            if message.needsAction && !message.done {
                Button { model.setInboxDone(message.id, true) } label: { Image(systemName: "checkmark") }
                    .help("Mark Done")
            }
        }
        .buttonStyle(.borderless)
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func menu(_ message: InboxMessage) -> some View {
        if model.inboxReplyBlocker(message) == nil { Button("Reply") { reply(message) } }
        Button(message.done ? "Mark Not Done" : "Mark Done") { model.setInboxDone(message.id, !message.done) }
        Divider()
        Button("Copy ID (\(message.id))") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.id, forType: .string)
        }
        Button("Copy Text") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.body.isEmpty ? message.title : message.body, forType: .string)
        }
        if let id = message.sessionID, model.deck.session(id) != nil {
            Button("Show Session") { model.revealInSidebar(id) }
        }
    }

    private func reply(_ message: InboxMessage) {
        model.inboxUI.replyTo = message.id
        model.inboxUI.sendError = nil
    }

    @ViewBuilder
    private func decisionBubble(_ decision: OwnerDecision) -> some View {
        HStack(spacing: 0) {
            Group {
                switch decision.status {
                case .pending: DecisionCard(decision: decision, size: size)
                case .answered: AnsweredDecisionRow(decision: decision, size: size)
                case .cancelled: CancelledDecisionRow(decision: decision, size: size)
                }
            }
            .overlay {
                if focused { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2) }
            }
            .frame(maxWidth: 760, alignment: .leading)
            Spacer(minLength: 80)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: Composer

/// The bottom of the inbox: who it goes to (or the quoted message), the text, Send.
/// Return sends, Shift-Return adds a line.
struct InboxComposer: View {
    @Environment(AppModel.self) private var model
    let size: Double
    @FocusState private var focused: Bool

    var body: some View {
        let ui = model.inboxUI
        VStack(alignment: .leading, spacing: 6) {
            if let id = ui.replyTo, let message = model.inbox.message(id) {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").foregroundStyle(.secondary)
                    Text("Replying to \(message.session.isEmpty ? message.project : message.session): \(message.title)")
                        .font(.callout).lineLimit(1)
                    Spacer()
                    Button { ui.replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Cancel the reply")
                }
            } else {
                targetPicker
            }
            if let error = ui.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextEditor(text: Binding(get: { ui.draft }, set: { ui.draft = $0 }))
                    .font(.system(size: max(12, size * 0.9)))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 36, maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
                    .overlay(alignment: .topLeading) {
                        if ui.draft.isEmpty {
                            Text(ui.replyTo == nil ? "Write to the session… (Return sends, Shift-Return for a new line)" : "Your reply…")
                                .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        model.sendInboxDraft()
                        return .handled
                    }
                Button { model.sendInboxDraft() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                }
                .buttonStyle(.borderless)
                .disabled(ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return)")
            }
        }
        .padding(12)
        .onChange(of: ui.replyTo) { _, value in if value != nil { focused = true } }
        .onChange(of: ui.mainMode) { _, mode in if mode == .inbox { focused = true } }
    }

    private var targetPicker: some View {
        let claude = model.deck.sessions.filter { $0.kind == .claude }
        return HStack(spacing: 6) {
            Text("To").font(.callout).foregroundStyle(.secondary)
            Picker("To", selection: Binding(get: { model.inboxTarget }, set: { model.inboxUI.target = $0 })) {
                ForEach(claude) { session in
                    let project = model.deck.project(session.projectID)
                    Text(project.map { $0.name == session.name ? $0.name : "\(session.name) · \($0.name)" } ?? session.name)
                        .tag(UUID?.some(session.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 320)
            Spacer()
        }
        .controlSize(.small)
    }
}

// MARK: Main window and sidebar

/// The main window's content: the sessions, the inbox, or both (a split whose divider is
/// remembered). The sessions keep one view in every mode (hidden, not resized, in Inbox mode),
/// so terminals and tabs keep their state.
struct MainModeContainer: View {
    @Environment(AppModel.self) private var model
    @State private var appearedAt = Date()
    private let divider: CGFloat = 6
    private let minWidth: CGFloat = 300

    var body: some View {
        let mode = model.inboxUI.mainMode
        GeometryReader { geo in
            let inboxWidth = mode == .both ? max(minWidth, min(geo.size.width - minWidth, geo.size.width * model.inboxUI.splitFraction)) : geo.size.width
            ZStack(alignment: .topLeading) {
                WorkspaceView()
                    .padding(.leading, mode == .both ? inboxWidth + divider : 0)
                    .opacity(mode == .inbox ? 0 : 1)
                    .allowsHitTesting(mode != .inbox)
                    .accessibilityHidden(mode == .inbox)
                    .disabled(mode == .inbox)
                // Always there (hidden in Sessions mode), so its scroll position stays.
                HStack(spacing: 0) {
                    OwnerInboxView(visible: mode != .sessions).frame(width: inboxWidth)
                    if mode == .both {
                        PaneDivider(width: divider) { delta in
                            let width = inboxWidth + delta
                            model.inboxUI.splitFraction = Double(min(max(minWidth, width), geo.size.width - minWidth) / max(geo.size.width, 1))
                        }
                    }
                }
                .opacity(mode == .sessions ? 0 : 1)
                .allowsHitTesting(mode != .sessions)
                .accessibilityHidden(mode == .sessions)
                .disabled(mode == .sessions)
            }
        }
        // Asking for a session, a tab or a sidebar reveal while only the inbox shows: the
        // sessions come in beside it (Both), so the request is never invisible.
        .onChange(of: model.selectedSessionID) { surfaceSessions() }
        .onChange(of: model.tabs.selected) { surfaceSessions() }
        .onChange(of: model.sidebarReveal?.nonce) { surfaceSessions() }
        .onChange(of: mode) { _, new in
            // The hidden terminal mustn't keep the keyboard.
            if new == .inbox, let window = model.tabs.mainWindow, window.firstResponder is NSView,
               !(window.firstResponder is NSTextView) {
                window.makeFirstResponder(nil)
            }
        }
    }

    private func surfaceSessions() {
        // Not while the deck is still being restored at launch (it selects a session itself).
        guard Date().timeIntervalSince(appearedAt) > 3 else { return }
        if model.inboxUI.mainMode == .inbox { model.inboxUI.mainMode = .both }
    }
}

/// The toolbar's Sessions | Inbox | Both, with the badge.
struct MainModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.inboxBadgeCount
        Picker("View", selection: Binding(get: { model.inboxUI.mainMode }, set: { model.inboxUI.mainMode = $0 })) {
            ForEach(MainMode.allCases) { mode in
                Text(verbatim: mode == .inbox && count > 0 ? "\(mode.title) (\(count))" : mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .help("Sessions, the Owner Inbox, or both side by side (⌘⇧I switches)")
    }
}

/// Above the sidebar's waiting tray: the Owner Inbox with its unread needs-action messages; a
/// click shows it. No badge (and no "0") when nothing waits.
struct OwnerInboxTray: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.inboxBadgeCount
        VStack(spacing: 0) {
            Divider()
            Button { model.showOwnerInbox() } label: {
                HStack(spacing: 6) {
                    Image(systemName: count > 0 ? "tray.full" : "tray").foregroundStyle(count > 0 ? Color.orange : Color.secondary)
                    Text("Owner Inbox").sidebarFont(.callout, weight: .semibold)
                    Spacer()
                    if count > 0 {
                        Text("\(count)").sidebarFont(.caption, weight: .bold).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 1)
                            .background(Color.orange, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .sidebarRowPadding(7)
            .help("Messages from your sessions (⌘⇧I)")
        }
        .background(.bar)
    }
}

/// The inbox in a window of its own (Window › Owner Inbox), sharing the main window's state.
struct OwnerInboxWindowView: View {
    var body: some View {
        OwnerInboxView()
            .frame(minWidth: 420, minHeight: 360)
    }
}
