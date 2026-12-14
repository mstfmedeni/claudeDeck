import AppKit
import ClaudeDeckCore
import SwiftUI

/// The Owner Inbox's text size: ⌘+ / ⌘- / ⌘0 while the inbox is in front (the zoom key monitor
/// in ClaudeDeckApp.swift) and the filter menu's Larger / Smaller Text. Kept per user.
enum InboxTextSize {
    static let key = "inbox.textSize"
    static let range: ClosedRange<Double> = 12...24
    static let standard: Double = 15

    /// nil resets to the standard size.
    @MainActor static func zoom(by step: Double?) {
        let defaults = UserDefaults.windowState
        let current = defaults.object(forKey: key) as? Double ?? standard
        let next = step.map { current + $0 } ?? standard
        defaults.set(min(max(next, range.lowerBound), range.upperBound), forKey: key)
    }
}

/// How wide the inbox's messages run: Full (the pane's width less its margins; the default),
/// Medium or Narrow (a reading column). Kept per user.
enum InboxWidth: String, CaseIterable, Identifiable {
    case narrow, medium, full
    var id: String { rawValue }
    static let key = "inbox.messageWidth"

    var title: String {
        switch self {
        case .narrow: String(localized: "Narrow")
        case .medium: String(localized: "Medium")
        case .full: String(localized: "Full")
        }
    }

    /// The session messages' column; the owner's bubbles take up to 85% of it.
    var column: CGFloat {
        switch self {
        case .narrow: 640
        case .medium: 900
        case .full: .infinity
        }
    }
}

/// Text Size and Message Width, shared by the inbox's menu and Settings.
struct InboxDisplayMenu: View {
    @AppStorage(InboxTextSize.key, store: .windowState) private var size = InboxTextSize.standard
    @AppStorage(InboxWidth.key, store: .windowState) private var width = InboxWidth.full

    var body: some View {
        Section("Text Size: \(Int(size)) pt") {
            // ⌘+ / ⌘- / ⌘0 go through the app's zoom keys (ClaudeDeckApp) while the inbox is in front.
            Button("Larger Text (⌘+)") { InboxTextSize.zoom(by: 1) }
                .disabled(size >= InboxTextSize.range.upperBound)
            Button("Smaller Text (⌘-)") { InboxTextSize.zoom(by: -1) }
                .disabled(size <= InboxTextSize.range.lowerBound)
            Button("Actual Size (⌘0)") { InboxTextSize.zoom(by: nil) }
        }
        Picker("Message Width", selection: $width) {
            ForEach(InboxWidth.allCases) { Text($0.title).tag($0) }
        }
    }
}

// MARK: The conversation

/// The Owner Inbox read like a messaging app: a plain flow of messages (no boxes), a light
/// header (sender, project, time) once per run of messages from the same sender, day
/// separators, the owner's own messages right-aligned in a soft bubble. Only decisions are cards.
struct OwnerInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var activeState
    @AppStorage(InboxTextSize.key, store: .windowState) private var size = InboxTextSize.standard
    @AppStorage(InboxWidth.key, store: .windowState) private var width = InboxWidth.full
    /// On screen (the main window keeps it, hidden, while it shows the sessions: its scroll
    /// position stays). Hidden, nothing is marked read.
    var visible = true
    /// Window › Owner Inbox (its own window): ⌘F is always the inbox's search there.
    var ownWindow = false
    @State private var atBottom = true
    @State private var newBelow = false
    /// The entry a scroll request asked for, highlighted for a moment.
    @State private var focused: String?
    /// How many of the newest rows show (Earlier Messages adds a page).
    @State private var window = Self.page
    static let page = 120

    var body: some View {
        let ui = model.inboxUI
        let all = InboxTimeline.entries(messages: model.inbox.messages, decisions: model.decisions.decisions)
        let entries = InboxQuery.apply(model.inboxEffectiveFilter, to: all, seenUntil: model.inbox.seenUntil)
            .filter { entry in
                // A done message shows as one line: its answers show once it's opened.
                if case .reply(let message, _) = entry, message.done, !ui.expandedDone.contains(message.id) { return false }
                return true
            }
        let rows = InboxLayout.rows(entries)
        VStack(spacing: 0) {
            InboxHeader(all: all, findKey: ownWindow || model.inboxUI.mainMode == .inbox)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    // A plain stack of the newest rows (a lazy one was seen to leave the end blank
                    // with tall rows at a bottom anchor); older ones a page at a time.
                    VStack(alignment: .leading, spacing: 0) {
                        if entries.isEmpty {
                            if all.isEmpty { emptyState } else { noMatch }
                        }
                        if rows.count > window {
                            Button {
                                window += Self.page
                            } label: {
                                Label("Earlier Messages", systemImage: "arrow.up.circle").font(.system(size: size * 0.85))
                            }
                            .buttonStyle(.borderless)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10)
                        }
                        ForEach(rows.suffix(window)) { row in
                            switch row {
                            case .day(let day):
                                InboxDaySeparator(day: day, size: size)
                            case .entry(let entry, let header):
                                InboxRowView(entry: entry, header: header, size: size, column: width.column, focused: focused == entry.id)
                                    .id(entry.id)
                            }
                        }
                        Color.clear.frame(height: 1).id("inbox-bottom")
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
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
                    if entries.last?.isOwner == true { model.inboxUI.seenGate.ownerActed() }
                    if atBottom || entries.last?.isOwner == true {
                        withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        markSeen()
                    } else {
                        newBelow = true
                    }
                }
                .onChange(of: ui.scrollRequest) { _, request in
                    guard let request else { return }
                    // An entry asked for opens if it's a one-line done one.
                    ui.expandedDone.insert(request.id)
                    // An older entry than the rows shown: show down to it first.
                    if let index = rows.firstIndex(where: { $0.id == request.id }), rows.count - index > window {
                        window = rows.count - index + 10
                    }
                    focus(request.id)
                    // Not animated: an animated scroll was seen not to land while the display
                    // slept, and a jump to the highlighted entry reads fine.
                    DispatchQueue.main.async {
                        proxy.scrollTo(request.id, anchor: .center)
                        // Taken: showing the inbox again later starts at its end, not here.
                        if ui.scrollRequest == request { ui.scrollRequest = nil }
                    }
                }
                .onScrollPhaseChange { _, phase in
                    // The owner scrolled: being at the end now means he read it.
                    if phase == .interacting || phase == .decelerating {
                        model.inboxUI.seenGate.ownerActed()
                        markSeen()
                    }
                }
                .onAppear {
                    model.inboxUI.seenGate.appeared()
                    if let request = ui.scrollRequest {
                        focus(request.id)
                        DispatchQueue.main.async { proxy.scrollTo(request.id, anchor: .center) }
                    } else {
                        // Rows size themselves after the first pass: settle at the end.
                        DispatchQueue.main.async { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            if ui.scrollRequest == nil { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        }
                    }
                    markSeen()
                }
                .onChange(of: activeState) { _, state in
                    if state != .inactive { model.inboxUI.seenGate.activated() }
                    markSeen()
                }
                .onChange(of: visible) { _, shown in
                    // Sessions to Inbox: the owner showed it.
                    if shown { model.inboxUI.seenGate.ownerActed() }
                    // Laid out while hidden (Sessions mode): settle at the end once it shows.
                    if shown, atBottom, ui.scrollRequest == nil {
                        DispatchQueue.main.async { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            if atBottom { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        }
                    }
                    markSeen()
                }
                .overlay(alignment: .bottom) {
                    if newBelow {
                        Button {
                            withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        } label: {
                            Label("New messages", systemImage: "arrow.down").font(.callout.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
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
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// Highlights `id` briefly (a notification, an open item, a quoted line).
    private func focus(_ id: String) {
        focused = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if focused == id { withAnimation(.easeOut(duration: 0.6)) { focused = nil } }
        }
    }

    /// Read up to now: only while it's on screen in an active window, at the end of the timeline,
    /// and once the owner has done something with the inbox since launch (InboxSeenGate: the
    /// launch's restore alone marked everything read and cleared the badge).
    private func markSeen() {
        guard model.inboxUI.seenGate.allowsSeen(visible: visible, atBottom: atBottom, active: activeState != .inactive) else { return }
        model.inboxSeen()
    }

    private var noMatch: some View {
        VStack(spacing: 8) {
            Text("Nothing matches").font(.headline)
            Button("Show Everything") {
                model.inboxUI.filter = InboxFilter()
                model.inboxUI.followCurrentProject = false
                model.inboxUI.searching = false
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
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

/// "Today", "Yesterday", a weekday or a date, centered between days.
struct InboxDaySeparator: View {
    let day: Date
    let size: Double

    var body: some View {
        Text(Self.title(day))
            .font(.system(size: size * 0.8, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, size * 1.6)
            .padding(.bottom, size * 0.2)
    }

    static func title(_ day: Date) -> String {
        switch InboxLayout.dayName(day) {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .weekday(let date): date.formatted(.dateTime.weekday(.wide))
        case .date(let date):
            Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
                ? date.formatted(.dateTime.day().month(.wide)) : date.formatted(.dateTime.day().month(.wide).year())
        }
    }
}

// MARK: Rows

/// One entry of the conversation: a session's message or answer (plain, left), the owner's
/// message or reply (a soft bubble, right), or a decision (a card).
struct InboxRowView: View {
    @Environment(AppModel.self) private var model
    let entry: InboxTimelineEntry
    /// Shows the sender line (the first of a run).
    let header: Bool
    let size: Double
    /// The session messages' width (InboxWidth; infinity: the pane's); the owner's bubbles take
    /// up to 85% of it.
    let column: CGFloat
    let focused: Bool
    @State private var hovering = false
    /// Done was asked on a message with open follow-ups: the dialog asks about them.
    @State private var doneWithFollowUps: String?

    private var ownerColumn: CGFloat { column == .infinity ? .infinity : column * 0.85 }

    var body: some View {
        Group {
            switch entry {
            case .decision(let decision) where decision.status != .pending:
                settled(entry.id, project: decision.project, title: decision.question,
                        status: decision.status == .answered ? String(localized: "Answered: \(decision.answer ?? "")") : String(localized: "Cancelled"),
                        symbol: decision.status == .answered ? "checkmark.circle.fill" : "xmark.circle",
                        at: decision.answeredAt ?? decision.cancelledAt ?? decision.createdAt) { decisionRow(decision) }
            case .decision(let decision): decisionRow(decision)
            case .message(let message) where message.done && !message.isFromOwner:
                settled(entry.id, project: message.project, title: message.title, status: String(localized: "Marked Done"),
                        symbol: "checkmark.circle.fill", at: message.createdAt) { sessionRow(message, reply: nil) }
            case .message(let message):
                if message.isFromOwner { ownerRow(message, text: message.body, quote: nil, delivery: message.delivery, at: message.createdAt) }
                else { sessionRow(message, reply: nil) }
            case .reply(let message, let reply):
                if reply.from == .owner { ownerRow(message, text: reply.text, quote: message.title, delivery: reply.delivery, at: reply.at) }
                else { sessionRow(message, reply: reply) }
            }
        }
        .padding(.top, header ? size * 1.25 : size * 0.7)
        .background {
            // A notification's or an open item's entry, highlighted for a moment.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(focused ? 0.10 : 0))
                .padding(.horizontal, -10)
                .padding(.top, header ? size * 0.75 : 0)
                .padding(.bottom, -size * 0.35)
        }
    }

    // MARK: Done and settled: one line

    /// A done message or a settled decision: one line (project, title, how it ended) that opens
    /// the whole entry on a click and closes it again.
    @ViewBuilder
    private func settled<Full: View>(_ id: String, project: String, title: String, status: String, symbol: String,
                                     at date: Date, @ViewBuilder full: () -> Full) -> some View {
        let open = model.inboxUI.expandedDone.contains(id)
        VStack(alignment: .leading, spacing: size * 0.4) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if open { model.inboxUI.expandedDone.remove(id) } else { model.inboxUI.expandedDone.insert(id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(.tertiary)
                        .frame(width: size * 0.7)
                    Image(systemName: symbol).font(.system(size: size * 0.8))
                        .foregroundStyle(symbol == "xmark.circle" ? Color.secondary : Color.green.opacity(0.8))
                    if !project.isEmpty { InboxProjectTag(project: project, size: size * 0.9) }
                    Text(verbatim: title).font(.system(size: size * 0.93)).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(1)
                    Text(verbatim: status).font(.system(size: size * 0.82, weight: .medium)).foregroundStyle(.tertiary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(date, format: .dateTime.hour().minute()).font(.system(size: size * 0.75)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? String(localized: "Collapse") : String(localized: "Show details"))
            if open { full() }
        }
        .frame(maxWidth: column, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: A session's message or answer

    /// The session's name as shown after the project tag: empty when it only repeats the
    /// project ("P" or "P · P"), without the "P · " prefix otherwise.
    static func sessionLabel(_ session: String, project: String) -> String {
        guard !project.isEmpty else { return session }
        var name = session
        if name.hasPrefix(project + " · ") { name.removeFirst(project.count + 3) }
        return name == project ? "" : name
    }

    private func sessionRow(_ message: InboxMessage, reply: InboxReply?) -> some View {
        let open = reply == nil && message.isOpen
        return VStack(alignment: .leading, spacing: size * 0.3) {
            if header { senderLine(message, at: reply?.at ?? message.createdAt).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: size * 0.4) {
                if let reply {
                    let answered = reply.answers.flatMap { id in message.replies.first { $0.id == id }?.text } ?? (message.isFromOwner ? message.body : message.title)
                    quoteLine(answered, symbol: "arrow.turn.down.right") { model.inboxUI.scrollRequest = InboxScrollRequest(id: message.id) }
                    InboxMarkdownView(markdown: reply.text, size: size, runTarget: runTarget(message))
                } else {
                    messageBody(message)
                    footer(message)
                }
            }
            // Each message sits on a quiet surface so consecutive ones don't run together;
            // needs action adds a thin accent rule on its leading edge.
            .padding(.horizontal, size * 1.0)
            .padding(.vertical, size * 0.75)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .leading) {
                if open {
                    UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, style: .continuous)
                        .fill(Color.orange).frame(width: 3)
                }
            }
        }
        .frame(maxWidth: column, alignment: .leading)
        .opacity(reply == nil && message.done ? 0.55 : 1)
        // The actions sit inside the row and the hover is tracked after them: moving onto them
        // keeps them (an overlay outside the tracked area hid them as the pointer reached them).
        .overlay(alignment: .topTrailing) {
            if hovering { hoverActions(message, reply: reply).padding(.top, header ? size * 1.6 : size * 0.3).padding(.trailing, 6) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menu(message, text: reply?.text) }
        .confirmationDialog("Mark its follow-ups done too?", isPresented: Binding(
            get: { doneWithFollowUps == message.id && reply == nil }, set: { if !$0 { doneWithFollowUps = nil } }
        )) {
            Button("Mark All Done") {
                model.setInboxDone(message.id, true)
                for followUp in InboxQuery.followUps(of: message.id, in: model.inbox.messages) where !followUp.done {
                    model.setInboxDone(followUp.id, true)
                }
            }
            Button("Only This One") { model.setInboxDone(message.id, true) }
            Button("Cancel", role: .cancel) {}
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Name (a click shows the session), project, time; quiet.
    private func senderLine(_ message: InboxMessage, at date: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if !message.project.isEmpty { InboxProjectTag(project: message.project, size: size) }
            // The session's name after the project's (alone when the post has no project).
            let name = InboxRowView.sessionLabel(message.session, project: message.project)
            if !name.isEmpty {
                if let id = message.sessionID, model.deck.session(id) != nil {
                    Button { model.revealInSidebar(id) } label: {
                        Text(verbatim: name).font(.system(size: size * 0.93, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .help("Show this session")
                } else {
                    Text(verbatim: name).font(.system(size: size * 0.93, weight: .semibold))
                }
            }
            Text(date, format: .dateTime.hour().minute()).font(.system(size: size * 0.8)).foregroundStyle(.tertiary)
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func messageBody(_ message: InboxMessage) -> some View {
        if let ref = message.ref { refLine(ref) }
        switch message.kind {
        case .mirror where !message.body.isEmpty:
            // A mirrored answer's title is its own first line: the body says it.
            InboxMarkdownView(markdown: message.body, size: size, runTarget: runTarget(message))
        case .notify where message.body.isEmpty:
            Text(message.title).font(.system(size: size)).textSelection(.enabled).lineSpacing(size * 0.25)
        default:
            Text(message.title).font(.system(size: size, weight: .semibold)).textSelection(.enabled).lineSpacing(size * 0.2)
            if !message.body.isEmpty {
                InboxMarkdownView(markdown: message.body, size: size, runTarget: runTarget(message))
            }
        }
    }

    /// The posting Claude session, when it still exists: its command blocks can be run there.
    private func runTarget(_ message: InboxMessage) -> InboxRunTarget? {
        guard let id = message.sessionID, let session = model.deck.session(id), session.kind == .claude else { return nil }
        return InboxRunTarget(session: id, name: session.name, message: message.id)
    }

    /// Under a session's message: Done while it waits on the owner (one click), else its state
    /// as small text.
    @ViewBuilder
    private func footer(_ message: InboxMessage) -> some View {
        let answered = message.isAnswered
        let blocked = message.sessionID != nil && model.inboxReplyBlocker(message) != nil
        let followUps = InboxQuery.followUps(of: message.id, in: model.inbox.messages)
        if message.isOpen || answered || message.done || message.kind == .ask || blocked || !followUps.isEmpty {
            HStack(spacing: 10) {
                if message.isOpen {
                    Button { markDone(message) } label: {
                        Label("Mark as Done", systemImage: "checkmark").font(.system(size: size * 0.82, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Mark Done")
                } else if message.done {
                    Label("Marked done", systemImage: "checkmark").font(.system(size: size * 0.8)).foregroundStyle(.secondary)
                }
                if message.sessionID != nil, model.inboxReplyBlocker(message) == nil {
                    Button { startReply(message) } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left").font(.system(size: size * 0.82, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if answered { Text("The session answered").font(.system(size: size * 0.8)).foregroundStyle(.secondary) }
                if message.kind == .ask, !message.done { Text("Question").font(.system(size: size * 0.8)).foregroundStyle(.secondary) }
                if let last = followUps.last {
                    // The follow-ups stay in the timeline where they came; this jumps to the newest.
                    Button { model.inboxUI.scrollRequest = InboxScrollRequest(id: last.id) } label: {
                        Text("\(followUps.count) follow-ups").font(.system(size: size * 0.8))
                    }
                    .buttonStyle(.link)
                    .help("Show the newest follow-up")
                }
                if blocked, let reason = model.inboxReplyBlocker(message) {
                    Text(reason).font(.system(size: size * 0.8)).foregroundStyle(.tertiary)
                }
            }
            .padding(.top, size * 0.1)
        }
    }

    /// Done; with follow-ups not done yet, it asks whether they are done too.
    private func markDone(_ message: InboxMessage) {
        let open = InboxQuery.followUps(of: message.id, in: model.inbox.messages).filter { !$0.done }
        if open.isEmpty { model.setInboxDone(message.id, true) } else { doneWithFollowUps = message.id }
    }

    /// A follow-up's line: what it follows (a message or a decision), one quiet line.
    @ViewBuilder
    private func refLine(_ ref: String) -> some View {
        let title = model.inbox.message(ref)?.title ?? model.decisions.decision(ref)?.question ?? ref
        quoteLine(title, symbol: "arrowshape.turn.up.backward") { model.inboxUI.scrollRequest = InboxScrollRequest(id: ref) }
    }

    /// A small, clickable quote of what this answers or follows.
    private func quoteLine(_ text: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: symbol).font(.system(size: size * 0.7))
                Text(OwnerInbox.oneLine(text)).lineLimit(1)
            }
            .font(.system(size: size * 0.82))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Show what it refers to")
    }

    private func hoverActions(_ message: InboxMessage, reply: InboxReply?) -> some View {
        HStack(spacing: 2) {
            if model.inboxReplyBlocker(message) == nil {
                Button { startReply(message) } label: { Image(systemName: "arrowshape.turn.up.left") }
                    .help("Reply")
            }
            if reply == nil, message.needsAction {
                Button { if message.done { model.setInboxDone(message.id, false) } else { markDone(message) } } label: {
                    Image(systemName: message.done ? "arrow.uturn.backward" : "checkmark")
                }
                .help(message.done ? "Mark Not Done" : "Mark Done")
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
    }

    @ViewBuilder
    private func menu(_ message: InboxMessage, text: String?) -> some View {
        if model.inboxReplyBlocker(message) == nil { Button("Reply") { startReply(message) } }
        Button(message.done ? "Mark Not Done" : "Mark Done") { if message.done { model.setInboxDone(message.id, false) } else { markDone(message) } }
        Divider()
        Button("Copy Text") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text ?? (message.body.isEmpty ? message.title : message.body), forType: .string)
        }
        Button("Copy ID (\(message.id))") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.id, forType: .string)
        }
        if let id = message.sessionID, model.deck.session(id) != nil {
            Button("Show Session") { model.revealInSidebar(id) }
        }
    }

    private func startReply(_ message: InboxMessage) {
        model.inboxUI.replyTo = message.id
        model.inboxUI.sendError = nil
    }

    // MARK: The owner's message or reply

    private func ownerRow(_ message: InboxMessage, text: String, quote: String?, delivery: String?, at date: Date) -> some View {
        VStack(alignment: .trailing, spacing: size * 0.3) {
            if header {
                HStack(spacing: 6) {
                    Text("You →")
                    if !message.project.isEmpty { InboxProjectTag(project: message.project, size: size) }
                    let session = InboxRowView.sessionLabel(message.session, project: message.project)
                    if !session.isEmpty { Text(verbatim: session) }
                    Text(date, format: .dateTime.hour().minute()).foregroundStyle(.tertiary)
                }
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: size * 0.35) {
                if let quote {
                    quoteLine(quote, symbol: "arrowshape.turn.up.left") { model.inboxUI.scrollRequest = InboxScrollRequest(id: message.id) }
                }
                InboxMarkdownView(markdown: text, size: size)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let delivery { deliveryLine(delivery) }
        }
        .frame(maxWidth: ownerColumn, alignment: .trailing)
        // The owner's bubbles always leave room on the left (the sessions' side).
        .padding(.leading, 96)
        .contextMenu {
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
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
        return Text(text).font(.system(size: size * 0.75)).foregroundStyle(.tertiary)
    }

    // MARK: Decisions (the only cards)

    private func decisionRow(_ decision: OwnerDecision) -> some View {
        Group {
            switch decision.status {
            case .pending: DecisionCard(decision: decision, size: size)
            case .answered: AnsweredDecisionRow(decision: decision, size: size * 0.93)
            case .cancelled: CancelledDecisionRow(decision: decision, size: size * 0.93)
            }
        }
        .frame(maxWidth: column, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Markdown

/// An inbox text's markdown at the inbox's size: headings, paragraphs (line breaks kept),
/// lists, quotes, tables and quiet code blocks with a copy button on hover.
struct InboxMarkdownView: View {
    @Environment(AppModel.self) private var model
    let markdown: String
    let size: Double
    /// Long texts (InboxMarkdown.isLong) show their first blocks and Show More.
    var collapsible = false
    /// The posting session that command blocks can be run in ("Run in <name>" on hover).
    var runTarget: InboxRunTarget?
    @State private var expanded = false

    var body: some View {
        let all = InboxMarkdown.blocks(markdown)
        let long = collapsible && InboxMarkdown.isLong(markdown)
        let blocks = long && !expanded ? InboxMarkdown.preview(all).blocks : all
        VStack(alignment: .leading, spacing: size * 0.55) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
            if long {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    Label(expanded ? "Show Less" : "Show More", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: size * 0.82, weight: .medium))
                }
                .buttonStyle(.borderless)
            }
        }
        .textSelection(.enabled)
        // Inbox, decision and wait ids open here, not through Launch Services (another copy).
        .environment(\.openURL, OpenURLAction { url in
            guard let link = OwnerLink(url: url) else { return .systemAction }
            model.open(link)
            return .handled
        })
    }

    @ViewBuilder
    private func view(for block: InboxMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(.system(size: size * (level == 1 ? 1.3 : level == 2 ? 1.16 : 1.04), weight: level == 1 ? .bold : .semibold))
                .padding(.top, size * 0.3)
        case .paragraph(let text):
            Text(Self.inline(text)).font(.system(size: size)).lineSpacing(size * 0.3)
        case .bullet(let depth, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: size * 0.45) {
                Text(verbatim: marker).foregroundStyle(.secondary).frame(minWidth: size * 0.7, alignment: .trailing)
                Text(Self.inline(text)).lineSpacing(size * 0.3)
            }
            .font(.system(size: size))
            .padding(.leading, CGFloat(depth) * size * 1.2)
        case .quote(let text):
            Text(Self.inline(text))
                .font(.system(size: size))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .code(let info, let text):
            InboxCodeBlock(info: info, code: text, size: size,
                           run: runTarget.flatMap { target in InboxMarkdown.runLines(info: info, code: text).map { (target, $0) } })
        case .rule:
            Divider()
        case .table(let header, let rows):
            // Rows separated by hairlines so wrapped cells stay with their row.
            Grid(alignment: .leading, horizontalSpacing: size * 1.1, verticalSpacing: size * 0.45) {
                GridRow {
                    ForEach(header.indices, id: \.self) {
                        Text(Self.inline(header[$0])).fontWeight(.semibold).foregroundStyle(.secondary)
                    }
                }
                ForEach(rows.indices, id: \.self) { row in
                    Divider().opacity(0.6)
                    GridRow(alignment: .firstTextBaseline) {
                        ForEach(rows[row].indices, id: \.self) { Text(Self.inline(rows[row][$0])).lineSpacing(size * 0.2) }
                    }
                }
            }
            .font(.system(size: size * 0.93))
            .padding(.vertical, size * 0.2)
        }
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return OwnerLink.linkify((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
    }
}

/// The session a command block can be run in: the message's posting session.
struct InboxRunTarget {
    let session: UUID
    let name: String
    let message: String
}

/// A fenced code block: monospaced on a subtle background, Copy on hover; a command block
/// (`! ` lines or ```run) also offers "Run in <session>" on hover, confirmed with the exact text.
struct InboxCodeBlock: View {
    @Environment(AppModel.self) private var model
    let info: String
    let code: String
    let size: Double
    /// Where and what to type (InboxMarkdown.runLines), nil for an ordinary block.
    var run: (target: InboxRunTarget, lines: [String])?
    @State private var hovering = false
    @State private var copied = false
    @State private var confirming = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(verbatim: code.isEmpty ? " " : code)
                .font(.system(size: size * 0.86, design: .monospaced))
                .lineSpacing(size * 0.15)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if hovering || copied {
                HStack(spacing: 6) {
                if let run, hovering {
                    Button { confirming = true } label: {
                        Label("Run in \(run.target.name)", systemImage: "play")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Type it into the session that posted it, after you confirm")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                }
                .padding(5)
            }
        }
        // Tracked after the overlay, so pointing at Copy or Run doesn't hide them.
        .onHover { hovering = $0 }
        .alert(run.map { String(localized: "Run in \($0.target.name)?") } ?? "", isPresented: $confirming) {
            if let run {
                Button("Run It") {
                    _ = model.runInboxCommands(run.lines, in: run.target.session, message: run.target.message)
                }
                .keyboardShortcut(.defaultAction)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: run.map { $0.lines.joined(separator: "\n") } ?? "")
        }
    }
}
