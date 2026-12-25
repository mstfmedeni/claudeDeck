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
    static let followKey = "inbox.followCurrentProject"
    static let sideKey = "inbox.onRight"
    static let scopeKey = "inbox.filterScope"

    var mainMode: MainMode {
        didSet { UserDefaults.windowState.set(mainMode.rawValue, forKey: Self.modeKey) }
    }
    /// The inbox's share of the width in Both mode.
    var splitFraction: Double {
        didSet { UserDefaults.windowState.set(splitFraction, forKey: Self.splitKey) }
    }
    /// Both mode: the inbox on the right of the sessions instead of the left (⇄ in the toolbar).
    var onRight: Bool {
        didSet { UserDefaults.windowState.set(onRight, forKey: Self.sideKey) }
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
    /// All / Open / Unread / Done, a project, the search text (InboxQuery). The scope is kept
    /// per user.
    var filter = InboxFilter() {
        didSet {
            guard filter.scope != oldValue.scope else { return }
            UserDefaults.windowState.set(filter.scope.rawValue, forKey: Self.scopeKey)
        }
    }
    /// Since launch, whether being on screen may mark the inbox read (InboxSeenGate).
    var seenGate = InboxSeenGate()
    /// "This Project": the inbox shows only the selected session's project, following the
    /// selection (filter.project is then ignored).
    var followCurrentProject: Bool {
        didSet { UserDefaults.windowState.set(followCurrentProject, forKey: Self.followKey) }
    }
    /// Done messages and settled decisions opened from their one line (ids); the rest stay one
    /// line, and a done message's answers hide with it.
    var expandedDone: Set<String> = []
    /// The search field shows (⌘F); Esc clears and hides it.
    var searching = false
    /// Bumped by ⌘F: the search field takes the keyboard.
    var searchFocus = 0
    /// "" is every project.
    var projectFilter: String {
        get { filter.project }
        set { filter.project = newValue }
    }
    var scrollRequest: InboxScrollRequest?
    /// The Decisions tab: the decision to scroll to and highlight (a notification's).
    var decisionFocus: InboxScrollRequest?
    /// Sessions whose pane shows what they asked (SessionDecisionsStrip open).
    var sessionAsidesOpen: Set<UUID> = []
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
        followCurrentProject = defaults.bool(forKey: Self.followKey)
        onRight = defaults.bool(forKey: Self.sideKey)
        filter.scope = InboxFilter.Scope(rawValue: defaults.string(forKey: Self.scopeKey) ?? "") ?? .all
    }

    /// ⌘⇧I: the inbox, or back to the sessions.
    func toggle() {
        mainMode = mainMode == .sessions ? .inbox : .sessions
    }
}

extension AppModel {
    /// The project of the selected session (the inbox's "This Project"), nil when none.
    var inboxCurrentProject: String? {
        guard let id = selectedSessionID, let session = deck.session(id) else { return nil }
        return deck.project(session.projectID)?.name
    }

    /// The filter the conversation applies: "This Project" narrows to the selected session's
    /// project (every project while no session is selected).
    var inboxEffectiveFilter: InboxFilter {
        var filter = inboxUI.filter
        if inboxUI.followCurrentProject { filter.project = inboxCurrentProject ?? "" }
        return filter
    }

    /// The selected session's project's Claude session: the selected one if it is a Claude
    /// session, else the project's first one.
    var inboxCurrentProjectTarget: UUID? {
        guard let selected = selectedSessionID, let session = deck.session(selected) else { return nil }
        if session.kind == .claude { return selected }
        return deck.sessions.first { $0.kind == .claude && $0.projectID == session.projectID }?.id
    }

    /// Where a new message goes by default: the current project's Claude session under "This
    /// Project", else the coordinator project's first Claude session, else the last one written
    /// to, else the selected one.
    var defaultInboxTarget: UUID? {
        let claude = deck.sessions.filter { $0.kind == .claude }
        // "This Project": the conversation is the selected session's project, so is the reply.
        if inboxUI.followCurrentProject, let current = inboxCurrentProjectTarget { return current }
        if let coordinator = claude.first(where: { deck.project($0.projectID)?.isCoordinator == true }) { return coordinator.id }
        if let last = inboxUI.lastTarget, claude.contains(where: { $0.id == last }) { return last }
        if let selected = selectedSessionID, claude.contains(where: { $0.id == selected }) { return selected }
        return claude.first?.id
    }

    /// This Project ⇄ All Projects, or the current project changed under "This Project": the
    /// recipient becomes the current project's Claude session (owner, 2026-12-15).
    func inboxScopeChanged(followToggled: Bool) {
        guard followToggled || inboxUI.followCurrentProject else { return }
        guard let current = inboxCurrentProjectTarget else { return }
        inboxUI.target = current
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

    /// The Owner Inbox's own badge (sidebar row, Inbox segment): open needs-action messages,
    /// read or not. Pending decisions have the Decisions row's badge, plain waits the Portfolio's.
    var inboxBadgeCount: Int { inbox.openCount }
    /// Everything waiting on the owner, each item once (the dock, the phone's app icon, pushes):
    /// pending decisions + open needs-action messages + plain owner waits, i.e. the three badges.
    var ownerWaitingCount: Int { ownerWaitItems.count }
}

// MARK: Composer

/// The bottom of the inbox: who it goes to (or the quoted message), the text, Send.
/// Return sends, Shift-Return adds a line.
struct InboxComposer: View {
    @Environment(AppModel.self) private var model
    let size: Double
    @FocusState private var focused: Bool
    /// The editor's own text. Bound straight to the shared draft, the text view was reset to an
    /// older draft whenever an update overtook the typing (a busy main thread, another inbox
    /// view), so letters vanished as they were typed. The draft follows this; this follows the
    /// draft only while the editor isn't being typed in, or when a send empties it.
    @State private var text = ""

    var body: some View {
        let ui = model.inboxUI
        VStack(alignment: .leading, spacing: 6) {
            Group {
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
            }
            // Also while replying: the recipient is ready when the reply is cancelled.
            .onChange(of: model.inboxUI.followCurrentProject) { model.inboxScopeChanged(followToggled: true) }
            .onChange(of: model.inboxCurrentProject) { model.inboxScopeChanged(followToggled: false) }
            if let error = ui.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextEditor(text: $text)
                    .font(.system(size: max(12, size * 0.9)))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 36, maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(ui.replyTo == nil ? "Write to the session… (Return sends, Shift-Return for a new line)" : "Your reply…")
                                .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        send()
                        return .handled
                    }
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                }
                .buttonStyle(.borderless)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return)")
            }
        }
        .padding(12)
        .onChange(of: ui.replyTo) { _, value in if value != nil { focused = true } }
        .onChange(of: ui.mainMode) { _, mode in if mode == .inbox { focused = true } }
        .onAppear { text = ui.draft }
        .onChange(of: text) { _, value in if ui.draft != value { ui.draft = value } }
        .onChange(of: ui.draft) { _, value in
            // While typing here only a send (which empties it) changes the text.
            if value != text, !focused || value.isEmpty { text = value }
        }
    }

    /// Sends what the editor shows, even if the draft hasn't caught up yet.
    private func send() {
        model.inboxUI.draft = text
        model.sendInboxDraft()
        text = model.inboxUI.draft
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
        let onRight = mode == .both && model.inboxUI.onRight
        GeometryReader { geo in
            let inboxWidth = mode == .both ? max(minWidth, min(geo.size.width - minWidth, geo.size.width * model.inboxUI.splitFraction)) : geo.size.width
            ZStack(alignment: onRight ? .topTrailing : .topLeading) {
                WorkspaceView()
                    .padding(onRight ? .trailing : .leading, mode == .both ? inboxWidth + divider : 0)
                    .opacity(mode == .inbox ? 0 : 1)
                    .allowsHitTesting(mode != .inbox)
                    .accessibilityHidden(mode == .inbox)
                    .disabled(mode == .inbox)
                // Always there (hidden in Sessions mode), so its scroll position stays.
                HStack(spacing: 0) {
                    if onRight { inboxDivider(inboxWidth: inboxWidth, total: geo.size.width, onRight: true) }
                    OwnerInboxView(visible: mode != .sessions).frame(width: inboxWidth)
                    if mode == .both, !onRight { inboxDivider(inboxWidth: inboxWidth, total: geo.size.width, onRight: false) }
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

    /// Dragging it toward the inbox shrinks the inbox, on either side.
    private func inboxDivider(inboxWidth: CGFloat, total: CGFloat, onRight: Bool) -> some View {
        PaneDivider(width: divider) { delta in
            let width = inboxWidth + (onRight ? -delta : delta)
            model.inboxUI.splitFraction = Double(min(max(minWidth, width), total - minWidth) / max(total, 1))
        }
        .contextMenu {
            Button(onRight ? "Move Inbox to the Left" : "Move Inbox to the Right") { model.inboxUI.onRight.toggle() }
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
        HStack(spacing: 6) {
            Picker("View", selection: Binding(get: { model.inboxUI.mainMode }, set: { model.inboxUI.mainMode = $0 })) {
                ForEach(MainMode.allCases) { mode in
                    Text(verbatim: mode == .inbox && count > 0 ? "\(mode.title) (\(count))" : mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Sessions, the Owner Inbox, or both side by side (⌘⇧I switches)")
            if model.inboxUI.mainMode == .both {
                Button { model.inboxUI.onRight.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help(model.inboxUI.onRight ? "Move Inbox to the Left" : "Move Inbox to the Right")
            }
        }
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
                    else if model.inbox.unreadInfoCount > 0 {
                        // Unread information only: a dot, not a number.
                        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            .accessibilityLabel(Text("Unread messages"))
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
        OwnerInboxView(ownWindow: true)
            .frame(minWidth: 420, minHeight: 360)
    }
}
