import SwiftUI

// The Portfolio on the phone and iPad (from a Mac with `RemoteSnapshot.Feature.portfolio`): one
// card per app project and "Waiting on you", everything that waits on the owner, oldest first.
// The iPhone has it as a tab, the iPad as a row in the session list. Notes and closing a wait go
// to the Mac (`portfolioNote`, `portfolioWaitDone`); the next snapshot shows the change, and
// until then the phone shows what it sent.

enum PortfolioFilter: String, CaseIterable, Identifiable {
    case apps, waiting
    var id: String { rawValue }
}

/// An app card's detail sheet.
struct PortfolioDetailRequest: Identifiable, Equatable {
    let id: UUID
}

/// The Portfolio's state on this device, shared by every window.
@MainActor
@Observable
final class PhonePortfolio {
    /// Apps / Waiting on you.
    var filter: PortfolioFilter = .apps
    /// "Show the Portfolio" (the daily digest's notification tap): every window's root takes it.
    var showRequest: InboxShowRequest?
    /// The card shown in the detail sheet.
    var detail: PortfolioDetailRequest?

    struct SentWait: Equatable {
        let done: Bool
        let at: Date
    }
    /// Waits closed or reopened from here, the Mac's snapshot not showing it yet.
    var waitSent: [String: SentWait] = [:]
    /// Notes saved from here, the Mac's snapshot not showing them yet.
    var notesSent: [UUID: SentNotes] = [:]

    struct SentNotes: Equatable {
        let text: String
        let at: Date
    }

    /// A new connection: what wasn't confirmed is shown as the Mac has it.
    func connectionStarted() {
        waitSent = [:]
        notesSent = [:]
    }
}

extension RemoteStore {
    /// The Portfolio, from a Mac that sends it.
    var portfolio: RemotePortfolio? { snapshot?.supports(RemoteSnapshot.Feature.portfolio) == true ? snapshot?.portfolio : nil }

    /// Items waiting on the owner past the reminder threshold (the tab's / row's badge).
    var portfolioOverdue: Int { portfolio?.overdue ?? 0 }

    /// Whether a wait is closed, as sent from here when the Mac hasn't confirmed it yet.
    func portfolioWaitIsDone(_ wait: PortfolioWait) -> Bool { portfolioUI.waitSent[wait.id]?.done ?? wait.done }

    /// "Waiting on you" without the waits closed from here.
    var portfolioOwnerItems: [OwnerWaitItem] {
        (portfolio?.owner ?? []).filter { item in item.kind != .wait || portfolioUI.waitSent[item.id]?.done != true }
    }

    /// A card's project status line (the Mac's sidebar status).
    func portfolioStatus(_ projectID: UUID) -> ProjectStatus? { projects.first { $0.id == projectID }?.status }

    /// Closes a wait (or opens it again) on the Mac.
    @discardableResult
    func setPortfolioWait(_ id: String, done: Bool) -> Bool {
        guard portfolio != nil, send(.portfolioWaitDone(id: id, done: done)) else { return false }
        portfolioUI.waitSent[id] = PhonePortfolio.SentWait(done: done, at: Date())
        return true
    }

    /// Replaces a card's notes on the Mac.
    @discardableResult
    func sendPortfolioNote(projectID: UUID, text: String) -> Bool {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Portfolio.maxNotes))
        guard portfolio != nil, send(.portfolioNote(projectID: projectID, text: text)) else { return false }
        portfolioUI.notesSent[projectID] = PhonePortfolio.SentNotes(text: text, at: Date())
        return true
    }

    /// Shows the Portfolio (the tab, the iPad's row), on Waiting on you when asked.
    func openPortfolio(waiting: Bool) {
        portfolioUI.filter = waiting ? .waiting : .apps
        // A card left open would hide the list the tap asked for.
        portfolioUI.detail = nil
        portfolioUI.showRequest = InboxShowRequest()
    }

    /// `claudedeck://inbox|decision|wait/<id>` or a tapped id: the inbox at the message, Your
    /// Decisions at the decision, Waiting on you for a wait.
    func open(_ link: OwnerLink) {
        switch link {
        case .inbox(let id), .decision(let id): openPortfolioRef(id)
        case .wait: openPortfolio(waiting: true)
        }
    }

    /// A wait's decision (Your Decisions, at it) or inbox message (the inbox, at it).
    func openPortfolioRef(_ ref: String) {
        portfolioUI.detail = nil
        if ref.hasPrefix("d_") {
            // The decision's own id (refs match in any case).
            inboxUI.decisionFocus = inboxDecisions.first { $0.id.caseInsensitiveCompare(ref) == .orderedSame }?.id ?? ref
            inboxUI.decisionsRequest = InboxShowRequest()
        } else {
            openInbox(at: ref)
        }
    }

    /// Every snapshot: what the Mac now shows (or refused a while ago) is no longer "sent".
    func portfolioSnapshotArrived(_ snapshot: RemoteSnapshot) {
        let ui = portfolioUI
        guard snapshot.supports(RemoteSnapshot.Feature.portfolio), let portfolio = snapshot.portfolio else {
            if !ui.waitSent.isEmpty { ui.waitSent = [:] }
            if !ui.notesSent.isEmpty { ui.notesSent = [:] }
            return
        }
        if !ui.waitSent.isEmpty {
            let now = Date()
            var waits: [String: Bool] = [:]
            for app in portfolio.apps { for wait in app.waits { waits[wait.id] = wait.done } }
            // A wait on the owner that is no longer in "Waiting on you" is closed.
            let open = Set(portfolio.owner.filter { $0.kind == .wait }.map(\.id))
            ui.waitSent = ui.waitSent.filter { id, sent in
                guard now.timeIntervalSince(sent.at) < 30 else { return false }
                if let done = waits[id] { return done != sent.done }
                return sent.done ? open.contains(id) : false
            }
        }
        if !ui.notesSent.isEmpty {
            let now = Date()
            ui.notesSent = ui.notesSent.filter { id, sent in
                guard now.timeIntervalSince(sent.at) < 30, let app = portfolio.apps.first(where: { $0.projectID == id }) else { return false }
                return app.notes != sent.text
            }
        }
    }
}

// MARK: Navigation

/// The session list's row (iPad): the Portfolio with what waits on the owner too long.
struct PortfolioRow: View {
    let portfolio: RemotePortfolio

    var body: some View {
        let overdue = portfolio.overdue
        NavigationLink(value: MacScreen.portfolio) {
            Label {
                HStack {
                    Text("Portfolio").listFont(.body)
                    Spacer(minLength: 4)
                    if overdue > 0 {
                        Text("\(overdue)").listFont(.caption, weight: .bold, monospacedDigit: true)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.orange, in: Capsule())
                    } else if !portfolio.owner.isEmpty {
                        Text("\(portfolio.owner.count) waiting").listFont(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("\(portfolio.apps.count) apps").listFont(.caption, monospacedDigit: true).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "square.grid.2x2").symbolRenderingMode(.hierarchical)
                    .foregroundStyle(overdue > 0 ? Color.orange : Color.secondary)
            }
        }
        .tag(MacScreen.portfolio)
    }
}

// MARK: The screen

struct PortfolioScreen: View {
    @Environment(RemoteStore.self) private var store
    /// The stage pill above the app list (nil: every stage), as on the Mac.
    @State private var stage: AppStage?

    var body: some View {
        let ui = store.portfolioUI
        let apps = store.portfolio?.apps ?? []
        let owner = store.portfolioOwnerItems
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PortfolioFilterBar(filter: Binding(get: { ui.filter }, set: { ui.filter = $0 }),
                                   apps: apps.count, waiting: owner.count, overdue: store.portfolioOverdue)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                switch ui.filter {
                case .apps: appsList(apps)
                case .waiting: waitingList(owner)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Portfolio")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(get: { ui.detail }, set: { ui.detail = $0 })) { request in
            NavigationStack {
                PortfolioAppDetail(projectID: request.id)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close") { ui.detail = nil }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func appsList(_ apps: [PortfolioApp]) -> some View {
        if apps.isEmpty {
            ContentUnavailableView {
                Label("No Apps Yet", systemImage: "square.grid.2x2")
            } description: {
                Text("Put app projects in the “Apps” group on the Mac, or have a session run claudedeck app set.")
            }
            .padding(.top, 40)
        }
        stagePills(apps)
        let shown = apps.filter { stage == nil || $0.stage == stage }
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, app in
            if index > 0 { Divider().padding(.leading, 60) }
            PortfolioAppRow(app: app)
        }
    }

    /// "All · In development 3 · Live 5 …": one pill per stage that has apps; a tap narrows the
    /// list to it, a second tap (or All) shows every app again.
    @ViewBuilder
    private func stagePills(_ apps: [PortfolioApp]) -> some View {
        let counts = Dictionary(grouping: apps.compactMap(\.stage), by: { $0 }).mapValues(\.count)
        let stages = AppStage.allCases.filter { (counts[$0] ?? 0) > 0 }
        if !stages.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    pill(String(localized: "All"), count: apps.count, color: .accentColor, on: stage == nil) { stage = nil }
                    ForEach(stages, id: \.self) { item in
                        pill(item.title, count: counts[item] ?? 0, color: PortfolioStageChip.color(item), on: stage == item) {
                            stage = stage == item ? nil : item
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: stages) { _, now in if let stage, !now.contains(stage) { self.stage = nil } }
        }
    }

    private func pill(_ title: String, count: Int, color: Color, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy) { action() }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(count)").font(.subheadline.weight(.bold).monospacedDigit()).opacity(0.75)
            }
            .foregroundStyle(on ? Color.white : color)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(on ? color : color.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder
    private func waitingList(_ items: [OwnerWaitItem]) -> some View {
        let days = store.portfolio?.overdueDays ?? 2
        if items.isEmpty {
            ContentUnavailableView {
                Label("Nothing Waits on You", systemImage: "checkmark.circle")
            } description: {
                Text("Decisions, inbox messages that need you and waits on you show up here, oldest first.")
            }
            .padding(.top, 40)
        } else if store.portfolioOverdue > 0 {
            Label("\(store.portfolioOverdue) waiting \(days) days or longer", systemImage: "clock.badge.exclamationmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.vertical, 6)
        }
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { Divider().padding(.leading, 48) }
            PortfolioOwnerRow(item: item, overdueDays: days)
        }
    }
}

/// Apps | Waiting on you, with their counts; the waiting count orange while something is overdue.
struct PortfolioFilterBar: View {
    @Binding var filter: PortfolioFilter
    let apps: Int
    let waiting: Int
    let overdue: Int

    var body: some View {
        HStack(spacing: 4) {
            segment(.apps, count: apps, alert: false) { Text("Apps") }
            segment(.waiting, count: waiting, alert: overdue > 0) { Text("Waiting on you") }
        }
        .padding(3)
        .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func segment(_ value: PortfolioFilter, count: Int, alert: Bool, @ViewBuilder title: () -> Text) -> some View {
        let selected = filter == value
        return Button {
            withAnimation(.snappy) { filter = value }
        } label: {
            HStack(spacing: 6) {
                title().font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(count)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(alert ? Color.white : Color.secondary)
                    .padding(.horizontal, alert ? 7 : 0)
                    .background(alert ? Color.orange : Color.clear, in: Capsule())
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if selected {
                    Capsule().fill(Color(.systemBackground)).shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Pieces

/// A rounded square with the project's initials (projects have no icons).
struct PortfolioMonogram: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        Text(Self.initials(name))
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.color(name).gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }

    /// "Receive SMS" → "RS", "floreAI" → "FA", "Chartu" → "C".
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }).filter { !$0.isEmpty }
        if words.count >= 2, let a = words[0].first, let b = words[1].first { return String([a, b]).uppercased() }
        guard let word = words.first, let first = word.first else { return "?" }
        // camelCase: the first letter and the next capital.
        if let capital = word.dropFirst().first(where: \.isUppercase) { return String([first, capital]).uppercased() }
        return String(first).uppercased()
    }

    private static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .red, .mint, .cyan, .brown]

    /// The same color for the same name on every launch (not `hashValue`, which is seeded).
    static func color(_ name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        return palette[sum % palette.count]
    }
}

/// The stage as a small colored chip ("Live", "In review"); a stage this build doesn't know as written.
struct PortfolioStageChip: View {
    let app: PortfolioApp

    var body: some View {
        if let raw = app.stageRaw, !raw.isEmpty {
            let color = Self.color(app.stage)
            Text(app.stage?.title ?? raw)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(color.opacity(0.14), in: Capsule())
                .lineLimit(1)
                .fixedSize()
        }
    }

    static func color(_ stage: AppStage?) -> Color {
        switch stage {
        case .dev: .blue
        case .review: .orange
        case .live: .green
        case .paused: .gray
        case .stopped: .red
        case nil: .secondary
        }
    }
}

enum PortfolioPhoneText {
    /// "1.2 in review · 1.2" (store state · version); nil when neither is set.
    static func storeLine(_ app: PortfolioApp) -> String? {
        let parts = [app.store, app.version].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func partySymbol(_ party: WaitParty) -> String {
        switch party {
        case .owner: "person.fill"
        case .apple: "apple.logo"
        case .supplier: "shippingbox"
        case .agent: "sparkles"
        }
    }

    /// The link's title for a wait's ref.
    static func refTitle(_ ref: String) -> String {
        ref.hasPrefix("d_") ? String(localized: "Open Decision") : String(localized: "Open Message")
    }
}

/// One wait: who it waits on, the text, for how long, its decision / message link; Done or
/// Reopen where asked.
struct PortfolioWaitLine: View {
    @Environment(RemoteStore.self) private var store
    let wait: PortfolioWait
    /// The detail's buttons (the list shows the waits only).
    var actions = false

    var body: some View {
        let done = store.portfolioWaitIsDone(wait)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: done ? "checkmark.circle" : PortfolioPhoneText.partySymbol(wait.on))
                .font(.subheadline)
                .foregroundStyle(done ? Color.green : wait.on == .owner ? Color.orange : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(wait.text).font(.body).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(wait.on.title).fontWeight(.semibold)
                    Text("·")
                    if done {
                        if let at = wait.doneAt {
                            Text("Closed \(at, format: .relative(presentation: .named))")
                        } else {
                            Text("Closed")
                        }
                    } else {
                        Text(Portfolio.ageText(since: wait.since))
                    }
                    if let ref = wait.ref, !done {
                        Text("·")
                        Button(PortfolioPhoneText.refTitle(ref)) { store.openPortfolioRef(ref) }
                            .buttonStyle(.borderless)
                            .fontWeight(.semibold)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if actions {
                Button(done ? String(localized: "Reopen") : String(localized: "Done")) {
                    store.setPortfolioWait(wait.id, done: !done)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.connection != .connected)
            }
        }
        .opacity(done ? 0.55 : 1)
    }
}

/// An app's card in the list: who it is, where it stands, its numbers and its open waits. A tap
/// on the top opens the detail; the waits' links are their own targets.
struct PortfolioAppRow: View {
    @Environment(RemoteStore.self) private var store
    let app: PortfolioApp

    var body: some View {
        let open = app.waits.filter { !store.portfolioWaitIsDone($0) }
        VStack(alignment: .leading, spacing: 10) {
            Button { store.portfolioUI.detail = PortfolioDetailRequest(id: app.projectID) } label: {
                HStack(alignment: .top, spacing: 14) {
                    PortfolioMonogram(name: app.project)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(app.project).font(.headline).lineLimit(1)
                            PortfolioStageChip(app: app)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        if let status = store.portfolioStatus(app.projectID), !status.text.isEmpty {
                            Text(status.text).font(.subheadline.weight(.medium))
                                .foregroundStyle(ProjectStatusLabel.color(status.tone))
                                .lineLimit(1)
                        }
                        if let description = app.description, !description.isEmpty {
                            Text(description).font(.body).foregroundStyle(.primary).lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        if let line = PortfolioPhoneText.storeLine(app) {
                            Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let metrics = Portfolio.metricsText(app) {
                            Text(metrics).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !open.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Open waits").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(open) { wait in PortfolioWaitLine(wait: wait) }
                }
                .padding(.leading, 58)
            }
        }
        .padding(.vertical, 14)
    }
}

/// One thing waiting on the owner: a tap opens its decision or message; a plain wait has Done.
struct PortfolioOwnerRow: View {
    @Environment(RemoteStore.self) private var store
    let item: OwnerWaitItem
    let overdueDays: Int

    var body: some View {
        let overdue = Portfolio.ageDays(since: item.since) >= overdueDays
        let hasCard = item.projectID.map { id in store.portfolio?.apps.contains { $0.projectID == id } == true } ?? false
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Self.symbol(item.kind))
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(overdue ? Color.orange : Color.secondary)
                .frame(width: 30)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.body).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    if !item.project.isEmpty {
                        if hasCard, let id = item.projectID {
                            Button(item.project) { store.portfolioUI.detail = PortfolioDetailRequest(id: id) }
                                .buttonStyle(.borderless)
                                .fontWeight(.semibold)
                        } else {
                            Text(item.project).fontWeight(.semibold)
                        }
                        Text("·")
                    }
                    Text(Portfolio.waitingText(since: item.since))
                        .foregroundStyle(overdue ? Color.orange : Color.secondary)
                        .fontWeight(overdue ? .semibold : .regular)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            // Done except on a decision (answered instead): a message is marked done, a wait closed.
            if item.kind != .decision {
                Button("Done") {
                    if item.kind == .message { store.setInboxDone(item.id, true) }
                    else { store.setPortfolioWait(item.id, done: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.connection != .connected)
            } else {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .padding(.top, 5)
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture { if let ref = item.ref { store.openPortfolioRef(ref) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.ref != nil ? .isButton : [])
        .accessibilityAction { if let ref = item.ref { store.openPortfolioRef(ref) } }
    }

    static func symbol(_ kind: OwnerWaitItem.Kind) -> String {
        switch kind {
        case .decision: "signpost.right.and.left"
        case .message: "tray"
        case .wait: "hourglass"
        }
    }
}

// MARK: Detail

/// Everything on one card: the facts, the open waits (Done), the recently closed ones (Reopen) and
/// the notes (Save replaces them on the Mac).
struct PortfolioAppDetail: View {
    @Environment(RemoteStore.self) private var store
    let projectID: UUID
    @State private var draft = ""
    @State private var seeded = false
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let app = store.portfolio?.apps.first(where: { $0.projectID == projectID }) {
                content(app)
            } else {
                ContentUnavailableView("App Not Found", systemImage: "square.grid.2x2")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ app: PortfolioApp) -> some View {
        let open = app.waits.filter { !store.portfolioWaitIsDone($0) }
        let closed = app.waits.filter { store.portfolioWaitIsDone($0) }.reversed()
        return ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header(app)
                facts(app)
                section(String(localized: "Open waits")) {
                    if open.isEmpty {
                        Text("Nothing open.").font(.body).foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(open.enumerated()), id: \.element.id) { index, wait in
                            if index > 0 { Divider().padding(.leading, 30) }
                            PortfolioWaitLine(wait: wait, actions: true)
                        }
                    }
                }
                if !closed.isEmpty {
                    section(String(localized: "Recently closed")) {
                        ForEach(Array(closed.enumerated()), id: \.element.id) { index, wait in
                            if index > 0 { Divider().padding(.leading, 30) }
                            PortfolioWaitLine(wait: wait, actions: true)
                        }
                    }
                }
                notes(app)
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(app.project)
        // Unsaved notes aren't swiped away with the sheet.
        .interactiveDismissDisabled(draft.trimmingCharacters(in: .whitespacesAndNewlines)
            != (store.portfolioUI.notesSent[projectID]?.text ?? app.notes).trimmingCharacters(in: .whitespacesAndNewlines))
        .onAppear {
            guard !seeded else { return }
            seeded = true
            draft = store.portfolioUI.notesSent[projectID]?.text ?? app.notes
        }
        // The Mac's notes changed (a session wrote them): follow while nothing is edited here.
        .onChange(of: app.notes) { old, new in
            if !editing, draft.trimmingCharacters(in: .whitespacesAndNewlines) == old.trimmingCharacters(in: .whitespacesAndNewlines) {
                draft = new
            }
        }
    }

    private func header(_ app: PortfolioApp) -> some View {
        HStack(alignment: .top, spacing: 14) {
            PortfolioMonogram(name: app.project, size: 60)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.project).font(.title2.weight(.bold))
                PortfolioStageChip(app: app)
                if let status = store.portfolioStatus(app.projectID), !status.text.isEmpty {
                    Text(status.text).font(.subheadline.weight(.medium))
                        .foregroundStyle(ProjectStatusLabel.color(status.tone))
                    if let summary = status.summary, !summary.isEmpty {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func facts(_ app: PortfolioApp) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let description = app.description, !description.isEmpty {
                Text(description).font(.body).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                fact(String(localized: "Store"), app.store)
                fact(String(localized: "Version"), app.version)
                fact(String(localized: "Downloads"), app.downloads.map { $0.formatted() })
                fact(String(localized: "Revenue"), app.revenue)
                if app.downloads != nil || app.revenue != nil {
                    fact(String(localized: "Period"), app.metricsPeriod ?? String(localized: "last 28 days"))
                }
            }
            if let at = app.updatedAt {
                Group {
                    if let who = app.updatedBy, !who.isEmpty {
                        Text("Updated \(at, format: .relative(presentation: .named)) · \(who)")
                    } else {
                        Text("Updated \(at, format: .relative(presentation: .named))")
                    }
                }
                .font(.footnote).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func fact(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value).multilineTextAlignment(.trailing)
            }
            .font(.body)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }

    private func notes(_ app: PortfolioApp) -> some View {
        // The wire cuts long notes (`RemotePortfolio.maxNotes` and "…"): saving them from here
        // would replace the Mac's whole text with the cut one.
        let cut = app.notes.count > RemotePortfolio.maxNotes
        let sent = store.portfolioUI.notesSent[projectID]?.text
        let current = (sent ?? app.notes).trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = draft.trimmingCharacters(in: .whitespacesAndNewlines) != current
        return section(String(localized: "Notes")) {
            if cut {
                Text(app.notes).font(.body).textSelection(.enabled)
                Text("These notes are longer than the phone gets. Edit them on the Mac.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                TextEditor(text: $draft)
                    .font(.body)
                    .focused($editing)
                    .frame(minHeight: 160)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                HStack {
                    if sent != nil {
                        Label("Saving…", systemImage: "arrow.up.circle").font(.footnote).foregroundStyle(.secondary)
                    } else if let at = app.notesUpdatedAt {
                        Text("Saved \(at, format: .relative(presentation: .named))").font(.footnote).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("Save") {
                        if store.sendPortfolioNote(projectID: projectID, text: draft) { editing = false }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!changed || store.connection != .connected)
                }
            }
        }
    }
}
