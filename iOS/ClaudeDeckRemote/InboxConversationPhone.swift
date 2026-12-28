import SwiftUI
import UserNotifications

// The Owner Inbox conversation on the phone and iPad, read like a messaging app (the Mac's
// OwnerInboxConversation.swift): a plain flow of messages, one light header per run from the
// same sender, day separators, the owner's own messages in a soft bubble on the right, only
// decisions as cards. Dynamic Type is the base; the inbox menu adds its own size on top.

/// The inbox's own text size on this device: nil follows Dynamic Type, else a step of
/// `ConversationTextSize.sizes`.
enum InboxPhoneText {
    static let key = "inbox.textStep"
    /// -1: Dynamic Type (the default).
    static let system = -1

    static func size(_ step: Int) -> DynamicTypeSize? { step < 0 ? nil : ConversationTextSize.size(step) }

    /// One step larger or smaller than what shows now (`current`: the environment's size).
    static func step(_ step: Int, by delta: Int, current: DynamicTypeSize) -> Int {
        let base = step >= 0 ? step : (ConversationTextSize.sizes.firstIndex(of: current) ?? ConversationTextSize.standard)
        return ConversationTextSize.step(base, by: delta)
    }
}

/// How wide the messages run on this device: Full (the default) or a reading column (iPad).
enum InboxPhoneWidth: String, CaseIterable, Identifiable {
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

    var column: CGFloat {
        switch self {
        case .narrow: 560
        case .medium: 760
        case .full: .infinity
        }
    }
}

/// The Owner Inbox as one conversation, a composer at the bottom.
struct InboxScreen: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var systemSize
    @AppStorage(InboxPhoneText.key) private var textStep = InboxPhoneText.system
    @AppStorage(InboxPhoneWidth.key) private var width = InboxPhoneWidth.full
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
        let all = store.inboxAllEntries()
        let entries = store.inboxEntries()
        let rows = InboxLayout.rows(entries)
        VStack(spacing: 0) {
            if !barHeader {
                padHeader
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    // Plain, not lazy: the snapshot holds ~40 messages and older ones come a page
                    // at a time; a lazy stack's estimates were seen to land past the end at the
                    // bottom anchor (a blank screen).
                    VStack(alignment: .leading, spacing: 0) {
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
                            .buttonStyle(.borderless)
                            .font(.footnote)
                            .padding(.top, 8)
                            .disabled(store.connection != .connected)
                        }
                        if entries.isEmpty {
                            if all.isEmpty { emptyState } else { noMatch }
                        }
                        ForEach(rows) { row in
                            switch row {
                            case .day(let day):
                                Text(Self.dayTitle(day))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 22)
                                    .padding(.bottom, 2)
                            case .entry(let entry, let header):
                                InboxRowPhone(entry: entry, header: header, column: width.column, focused: focused == entry.id)
                                    .id(entry.id)
                            }
                        }
                        Color.clear.frame(height: 1).id("inbox-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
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
                        // Rows size themselves after the first pass: settle at the end.
                        DispatchQueue.main.async { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        // Again once the rows have their real heights and the search drawer
                        // settled (the first pass can land past the end: an empty screen).
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            if store.inboxUI.scrollRequest == nil { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
                        }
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
        .dynamicTypeSize(InboxPhoneText.size(textStep) ?? systemSize)
        .background(Color(.systemBackground))
        .navigationTitle(barHeader ? String(localized: "Owner Inbox") : "")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(InboxSearchable(enabled: barHeader))
        .toolbar {
            if barHeader {
                ToolbarItem(placement: .topBarLeading) { projectMenu(all) }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    openMenu
                    filterMenu(all)
                }
            }
        }
    }

    static func dayTitle(_ day: Date) -> String {
        switch InboxLayout.dayName(day) {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .weekday(let date): date.formatted(.dateTime.weekday(.wide))
        case .date(let date):
            Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
                ? date.formatted(.dateTime.day().month(.wide)) : date.formatted(.dateTime.day().month(.wide).year())
        }
    }

    private func scroll(to request: InboxScrollRequest, proxy: ScrollViewProxy) {
        // Taken: showing the inbox again later starts at its end, not here.
        if store.inboxUI.scrollRequest == request { store.inboxUI.scrollRequest = nil }
        if request.id == "inbox-bottom" {
            withAnimation(.snappy) { proxy.scrollTo("inbox-bottom", anchor: .bottom) }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { focused = request.id }
        withAnimation(.snappy) { proxy.scrollTo(request.id, anchor: .center) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if focused == request.id { withAnimation(.easeOut(duration: 0.6)) { focused = nil } }
        }
    }

    /// Read up to the newest entry shown: only on screen, in front, at the end of the timeline.
    private func markSeen(_ entries: [InboxTimelineEntry]) {
        guard atBottom, scenePhase == .active else { return }
        store.inboxSeen(upTo: entries.map(\.date).max())
    }

    // MARK: Header (iPad's own; the iPhone's is the navigation bar)

    private var padHeader: some View {
        let ui = store.inboxUI
        return HStack(spacing: 12) {
            Text("Owner Inbox").font(.headline)
            projectMenu(store.inboxAllEntries())
            openMenu
            Spacer(minLength: 6)
            if ui.searching {
                TextField("Search", text: Binding(get: { ui.filter.search }, set: { ui.filter.search = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Button("Cancel") {
                    ui.filter.search = ""
                    ui.searching = false
                }
            } else {
                Button { ui.searching = true } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel(Text("Search"))
            }
            filterMenu(store.inboxAllEntries())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// "2 open": a toggle that narrows the conversation itself to what waits on the owner (the
    /// "Waiting on You" scope) and back to everything. A list in a menu read badly on the phone:
    /// long titles were cut and the rows had no context.
    @ViewBuilder
    private var openMenu: some View {
        let ui = store.inboxUI
        let open = InboxQuery.openItems(messages: store.inboxMessages, decisions: store.inboxDecisions)
        let active = ui.filter.scope == .open
        if !open.isEmpty || active {
            Button {
                ui.filter.scope = active ? .all : .open
            } label: {
                Text("\(open.count) open")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .foregroundStyle(active ? Color.white : Color.orange)
                    .background(Capsule().fill(active ? Color.orange : Color.orange.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("What waits on you"))
            .accessibilityAddTraits(active ? .isSelected : [])
        }
    }

    /// Current Project (the session opened last, when there is one) · All Projects · each project.
    private func projectPicker(_ unread: [String: Int]) -> some View {
        let ui = store.inboxUI
        return Picker("Project", selection: Binding(get: { ui.projectChoice }, set: { ui.projectChoice = $0 })) {
            if let current = ui.currentProject {
                Label(String(localized: "Current Project") + " · " + current, systemImage: "scope").tag(PhoneInbox.currentTag)
            }
            Text("All Projects").tag("")
            ForEach(store.inboxProjects, id: \.self) { project in
                let count = unread[project] ?? 0
                Text(verbatim: count > 0 ? "\(project) (\(count))" : project).tag(project)
            }
        }
    }

    /// The project shown, in plain sight (also in the filter menu): "All Projects ⌄" or its name.
    private func projectMenu(_ all: [InboxTimelineEntry]) -> some View {
        let ui = store.inboxUI
        let unread = InboxQuery.unreadByProject(all, seenUntil: store.inbox?.seenUntil ?? .distantPast)
        return Menu {
            projectPicker(unread)
        } label: {
            HStack(spacing: 3) {
                if ui.followCurrent { Image(systemName: "scope").font(.caption) }
                Text(verbatim: ui.filter.project.isEmpty ? String(localized: "All Projects") : ui.filter.project).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ui.filter.project.isEmpty ? Color.secondary : Color.accentColor)
        }
        .accessibilityLabel(Text("Project"))
    }

    /// One menu: All / Open / Unread, a project (with its unread count), text size, width.
    private func filterMenu(_ all: [InboxTimelineEntry]) -> some View {
        let ui = store.inboxUI
        let unread = InboxQuery.unreadByProject(all, seenUntil: store.inbox?.seenUntil ?? .distantPast)
        return Menu {
            Picker("Show", selection: Binding(get: { ui.filter.scope }, set: { ui.filter.scope = $0 })) {
                Text("All").tag(InboxFilter.Scope.all)
                Text("Waiting on You").tag(InboxFilter.Scope.open)
                Text("Unread").tag(InboxFilter.Scope.unread)
            }
            Menu("Project") {
                projectPicker(unread)
            }
            Section("Text Size") {
                Button { textStep = InboxPhoneText.step(textStep, by: 1, current: systemSize) } label: {
                    Label("Larger Text", systemImage: "textformat.size.larger")
                }
                Button { textStep = InboxPhoneText.step(textStep, by: -1, current: systemSize) } label: {
                    Label("Smaller Text", systemImage: "textformat.size.smaller")
                }
                if textStep != InboxPhoneText.system {
                    Button { textStep = InboxPhoneText.system } label: { Label("System Size", systemImage: "arrow.uturn.backward") }
                }
            }
            if !RootView.usesTabs {
                Picker("Message Width", selection: $width) {
                    ForEach(InboxPhoneWidth.allCases) { Text($0.title).tag($0) }
                }
            }
        } label: {
            Image(systemName: ui.filter.isNarrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(Text("Filter and view"))
    }

    private var noMatch: some View {
        VStack(spacing: 10) {
            Text("Nothing matches").font(.headline)
            Button("Show Everything") {
                store.inboxUI.filter = InboxFilter()
                store.inboxUI.searching = false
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

/// The iPhone's search: in the navigation bar, hidden until the list is pulled down.
private struct InboxSearchable: ViewModifier {
    @Environment(RemoteStore.self) private var store
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: Binding(get: { store.inboxUI.filter.search }, set: { store.inboxUI.filter.search = $0 }),
                               placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search"))
        } else {
            content
        }
    }
}

// MARK: Rows

/// One entry: a session's message or answer (plain, left), the owner's (a soft bubble, right),
/// or a decision (a card).
struct InboxRowPhone: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.sceneID) private var sceneID
    let entry: InboxTimelineEntry
    let header: Bool
    let column: CGFloat
    let focused: Bool
    /// Done was asked on a message with open follow-ups: the dialog asks about them.
    @State private var doneWithFollowUps = false

    var body: some View {
        Group {
            switch entry {
            case .decision(let decision): decisionRow(decision)
            case .message(let message):
                if message.isFromOwner { ownerRow(message, text: message.body, quote: nil, delivery: message.delivery, at: message.createdAt, replyID: nil) }
                else { sessionRow(message, reply: nil) }
            case .reply(let message, let reply):
                if reply.from == .owner { ownerRow(message, text: reply.text, quote: message.title, delivery: reply.delivery, at: reply.at, replyID: reply.id) }
                else { sessionRow(message, reply: reply) }
            }
        }
        .padding(.top, header ? 18 : 6)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(focused ? 0.12 : 0))
                .padding(.horizontal, -8)
                .padding(.top, header ? 10 : 0)
                .padding(.bottom, -4)
        }
    }

    // MARK: A session's message or answer

    private func sessionRow(_ message: InboxMessage, reply: InboxReply?) -> some View {
        let open = reply == nil && message.isOpen
        return VStack(alignment: .leading, spacing: 4) {
            if header { senderLine(message, at: reply?.at ?? message.createdAt).padding(.leading, 11) }
            VStack(alignment: .leading, spacing: 6) {
                if let reply {
                    let answered = reply.answers.flatMap { id in message.replies.first { $0.id == id }?.text } ?? (message.isFromOwner ? message.body : message.title)
                    quoteLine(answered, symbol: "arrow.turn.down.right") { store.inboxUI.scrollRequest = InboxScrollRequest(id: message.id) }
                    markdown(reply.text, message: message, cut: store.inboxCut.contains(reply.id))
                } else {
                    messageBody(message)
                    footer(message)
                }
            }
            .padding(.leading, 11)
            .overlay(alignment: .leading) {
                Capsule().fill(open ? Color.orange : Color.clear).frame(width: 3)
            }
        }
        .frame(maxWidth: column, alignment: .leading)
        .opacity(reply == nil && message.done ? 0.55 : 1)
        .contentShape(.contextMenuPreview, Rectangle())
        .contextMenu { menu(message, text: reply?.text) }
        .confirmationDialog("Mark its follow-ups done too?", isPresented: $doneWithFollowUps, titleVisibility: .visible) {
            Button("Mark All Done") {
                store.setInboxDone(message.id, true)
                for followUp in InboxQuery.followUps(of: message.id, in: store.inboxMessages) where !followUp.done {
                    store.setInboxDone(followUp.id, true)
                }
            }
            Button("Only This One") { store.setInboxDone(message.id, true) }
            Button("Cancel", role: .cancel) {}
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func senderLine(_ message: InboxMessage, at date: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            let name = message.session.isEmpty ? message.project : message.session
            if let id = message.sessionID, store.snapshot?.session(id) != nil {
                Button { store.open(id, in: sceneID) } label: {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            } else {
                Text(name).font(.subheadline.weight(.semibold))
            }
            if !message.project.isEmpty, message.project != message.session {
                Text(message.project).font(.footnote).foregroundStyle(.secondary)
            }
            Text(date, format: .dateTime.hour().minute()).font(.footnote).foregroundStyle(.tertiary)
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func messageBody(_ message: InboxMessage) -> some View {
        if let ref = message.ref {
            let title = store.inboxMessages.first { $0.id == ref }?.title ?? store.inboxDecisions.first { $0.id == ref }?.question ?? ref
            quoteLine(title, symbol: "arrowshape.turn.up.backward") { store.inboxUI.scrollRequest = InboxScrollRequest(id: ref) }
        }
        switch message.kind {
        case .mirror where !message.body.isEmpty:
            markdown(message.body, message: message, cut: store.inboxCut.contains(message.id))
        case .notify where message.body.isEmpty:
            Text(message.title).font(.body).textSelection(.enabled)
        default:
            Text(message.title).font(.body.weight(.semibold)).textSelection(.enabled)
            if !message.body.isEmpty { markdown(message.body, message: message, cut: store.inboxCut.contains(message.id)) }
        }
    }

    /// A session's text: collapsed when long (Show More also fetches a text cut for the wire),
    /// its command blocks runnable in the posting session.
    private func markdown(_ text: String, message: InboxMessage, cut: Bool) -> some View {
        InboxMarkdownPhone(text: text, collapsible: true, cut: cut, loading: store.inboxUI.loadingFull.contains(message.id),
                           onExpand: { if cut { store.loadWholeInboxMessage(message.id) } },
                           runTarget: runTarget(message))
    }

    /// The posting session, from a Mac that takes queued prompts (`Feature.queue`).
    private func runTarget(_ message: InboxMessage) -> InboxRunTargetPhone? {
        guard let id = message.sessionID, let session = store.snapshot?.session(id), !session.isTerminal,
              store.snapshot?.supports(RemoteSnapshot.Feature.queue) == true else { return nil }
        return InboxRunTargetPhone(session: id, name: session.name)
    }

    @ViewBuilder
    private func footer(_ message: InboxMessage) -> some View {
        let answered = message.isAnswered
        let canReply = store.canReply(to: message)
        let followUps = InboxQuery.followUps(of: message.id, in: store.inboxMessages)
        if message.isOpen || answered || message.done || !followUps.isEmpty {
            HStack(spacing: 14) {
                if message.isOpen {
                    Button { markDone(message) } label: { Label("Mark as Done", systemImage: "checkmark") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.connection != .connected)
                } else if message.done {
                    Label("Marked done", systemImage: "checkmark").foregroundStyle(.secondary)
                }
                if canReply, message.isOpen {
                    Button { startReply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                        .buttonStyle(.borderless)
                        .disabled(store.connection != .connected)
                }
                if answered { Text("The session answered").foregroundStyle(.secondary) }
                if let last = followUps.last {
                    // They stay in the timeline where they came; this jumps to the newest.
                    Button("\(followUps.count) follow-ups") { store.inboxUI.scrollRequest = InboxScrollRequest(id: last.id) }
                        .buttonStyle(.borderless)
                }
            }
            .font(.footnote)
            .padding(.top, 2)
        }
    }

    /// Done; with follow-ups not done yet, it asks whether they are done too.
    private func markDone(_ message: InboxMessage) {
        let open = InboxQuery.followUps(of: message.id, in: store.inboxMessages).filter { !$0.done }
        if open.isEmpty { store.setInboxDone(message.id, true) } else { doneWithFollowUps = true }
    }

    private func quoteLine(_ text: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: symbol).font(.caption2)
                Text(OwnerInbox.oneLine(text)).lineLimit(1)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func wholeButton(_ id: String) -> some View {
        Button {
            store.loadWholeInboxMessage(id)
        } label: {
            if store.inboxUI.loadingFull.contains(id) {
                ProgressView().controlSize(.small)
            } else {
                Label("Show All", systemImage: "text.append").font(.footnote.weight(.semibold))
            }
        }
        .buttonStyle(.borderless)
        .disabled(store.connection != .connected)
    }

    @ViewBuilder
    private func menu(_ message: InboxMessage, text: String?) -> some View {
        if store.canReply(to: message) {
            Button { startReply(message) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        Button { if message.done { store.setInboxDone(message.id, false) } else { markDone(message) } } label: {
            Label(message.done ? "Mark Not Done" : "Mark Done", systemImage: message.done ? "arrow.uturn.backward" : "checkmark")
        }
        Divider()
        Button { UIPasteboard.general.string = text ?? (message.body.isEmpty ? message.title : message.body) } label: {
            Label("Copy Text", systemImage: "doc.on.doc")
        }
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

    private func startReply(_ message: InboxMessage) {
        store.inboxUI.replyTo = message.id
        store.inboxUI.sendError = nil
    }

    // MARK: The owner's message or reply

    private func ownerRow(_ message: InboxMessage, text: String, quote: String?, delivery: String?, at date: Date, replyID: String?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if header {
                HStack(spacing: 5) {
                    Text("You → \(message.session.isEmpty ? message.project : message.session)")
                    Text(date, format: .dateTime.hour().minute()).foregroundStyle(.tertiary)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let quote {
                    quoteLine(quote, symbol: "arrowshape.turn.up.left") { store.inboxUI.scrollRequest = InboxScrollRequest(id: message.id) }
                }
                InboxMarkdownPhone(text: text)
                if let replyID, store.inboxCut.contains(replyID) { wholeButton(message.id) }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let delivery { deliveryLine(delivery) }
        }
        .contextMenu {
            Button { UIPasteboard.general.string = text } label: { Label("Copy Text", systemImage: "doc.on.doc") }
        }
        .frame(maxWidth: column == .infinity ? .infinity : column * 0.85, alignment: .trailing)
        // The owner's bubbles always leave room on the left (the sessions' side).
        .padding(.leading, 44)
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
        return Text(text).font(.caption2).foregroundStyle(.tertiary)
    }

    // MARK: Decisions (the only cards)

    private func decisionRow(_ decision: OwnerDecision) -> some View {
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
        .decisionCardChrome()
        .frame(maxWidth: column, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Markdown

/// The session a command block can be run in (the message's posting session).
struct InboxRunTargetPhone {
    let session: UUID
    let name: String
}

/// An inbox text's markdown in Dynamic Type: headings, paragraphs, lists, quotes, tables and
/// quiet code blocks (the copy button on them).
struct InboxMarkdownPhone: View {
    @Environment(RemoteStore.self) private var store
    let text: String
    /// Long texts (InboxMarkdown.isLong) show their first blocks and Show More.
    var collapsible = false
    /// The text was cut for the wire: Show More also fetches the whole message.
    var cut = false
    var loading = false
    var onExpand: (() -> Void)?
    /// The posting session that command blocks can be run in.
    var runTarget: InboxRunTargetPhone?
    @State private var expanded = false
    @State private var confirming: [String]?

    var body: some View {
        let all = InboxMarkdown.blocks(text)
        let long = collapsible && (cut || InboxMarkdown.isLong(text))
        let blocks = long && !expanded ? InboxMarkdown.preview(all).blocks : all
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
            if long {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                    if expanded { onExpand?() }
                } label: {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(expanded && !cut ? "Show Less" : "Show More", systemImage: expanded && !cut ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.semibold))
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard let link = OwnerLink(url: url) else { return .systemAction }
            store.open(link)
            return .handled
        })
        .alert(runTarget.map { String(localized: "Run in \($0.name)?") } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let runTarget, let lines = confirming {
                Button("Run It") {
                    // The same queue as the composer's text, one line per prompt, as the owner.
                    for line in lines { store.queuePrompt(runTarget.session, text: line) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: confirming?.joined(separator: "\n") ?? "")
        }
    }

    @ViewBuilder
    private func view(for block: InboxMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(OwnerLink.linkify(ChatEntryView.markdown(text)))
                .font(level == 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 3)
        case .paragraph(let text):
            Text(OwnerLink.linkify(ChatEntryView.markdown(text))).font(.body)
        case .bullet(let depth, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker).foregroundStyle(.secondary)
                Text(OwnerLink.linkify(ChatEntryView.markdown(text)))
            }
            .font(.body)
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            Text(OwnerLink.linkify(ChatEntryView.markdown(text)))
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .code(let info, let code):
            CodeBlockView(code: code)
            if let runTarget, let lines = InboxMarkdown.runLines(info: info, code: code) {
                Button { confirming = lines } label: {
                    Label("Run in \(runTarget.name)", systemImage: "play").font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .disabled(store.connection != .connected)
            }
        case .rule:
            Divider()
        case .table(let header, let rows):
            MarkdownTableView(header: header, rows: rows)
        }
    }
}
