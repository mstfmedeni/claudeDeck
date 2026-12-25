import ClaudeDeckCore
import SwiftUI

/// What the Portfolio views share: the filter and the open card.
@Observable
@MainActor
final class PortfolioUIState {
    enum Filter: String, Hashable {
        /// Every app card.
        case apps
        /// "Waiting on you": decisions, needs-action posts and waits on the owner.
        case owner
    }

    var filter: Filter = .apps
    /// The stage pill above the app list (nil: every stage).
    var stage: AppStage?
    /// The card shown in detail (nil: the list).
    var selected: UUID?
}

/// "Portföy": one card per app (what it does, where it stands, what it waits on) and "Waiting on
/// you" across everything. Read like the Owner Inbox: plain rows, big type (the inbox's text
/// size, ⌘+ / ⌘-), no boxes inside boxes.
struct PortfolioView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(InboxTextSize.key, store: .windowState) private var size = InboxTextSize.standard

    var body: some View {
        let ui = model.portfolioUI
        let cards = model.portfolioCards
        let owner = model.ownerWaitItems
        let now = model.portfolioClock
        VStack(spacing: 0) {
            header(cards: cards.count, owner: owner.count, overdue: model.portfolioOverdueCount)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let id = ui.selected, let card = cards.first(where: { $0.projectID == id }) {
                        PortfolioDetail(app: card, size: size, now: now)
                    } else if ui.filter == .owner {
                        ownerList(owner, cards: cards, now: now)
                    } else {
                        if ui.stage == nil, !owner.isEmpty { waitingSummary(owner, cards: cards, now: now) }
                        stagePills(cards)
                        appList(cards.filter { ui.stage == nil || $0.stage == ui.stage }, now: now)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .animation(.snappy(duration: 0.2), value: ui.selected)
        .animation(.snappy(duration: 0.2), value: ui.filter)
    }

    // MARK: Header

    private func header(cards: Int, owner: Int, overdue: Int) -> some View {
        @Bindable var ui = model.portfolioUI
        return HStack(spacing: 14) {
            if ui.selected != nil {
                Button { ui.selected = nil } label: {
                    Label("All Apps", systemImage: "chevron.left").font(.system(size: size * 0.9))
                }
                .buttonStyle(.borderless)
            }
            Text("Portfolio").font(.system(size: size * 1.4, weight: .bold)).lineLimit(1).fixedSize()
            Spacer(minLength: 8)
            // Narrow (a split pane): the counts always stay; the words go first.
            ViewThatFits(in: .horizontal) {
                filterPicker(cards: cards, owner: owner, overdue: overdue, short: false)
                filterPicker(cards: cards, owner: owner, overdue: overdue, short: true)
            }
            Menu {
                InboxDisplayMenu()
            } label: {
                Image(systemName: "textformat.size")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Text size (⌘+ / ⌘-)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func filterPicker(cards: Int, owner: Int, overdue: Int, short: Bool) -> some View {
        let ui = model.portfolioUI
        return Picker("", selection: Binding(get: { ui.filter }, set: { ui.filter = $0; ui.selected = nil })) {
            Text("Apps (\(cards))").tag(PortfolioUIState.Filter.apps)
            Group {
                if short { Text("You (\(owner))") }
                else if overdue > 0 { Text("Waiting on you (\(owner)) · \(overdue) overdue") }
                else { Text("Waiting on you (\(owner))") }
            }
            .tag(PortfolioUIState.Filter.owner)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .labelsHidden()
    }

    // MARK: Apps

    /// "All · In development 3 · Live 5 …": one pill per stage that has apps; a click narrows
    /// the list to it, a second click (or All) shows every app again.
    @ViewBuilder
    private func stagePills(_ cards: [PortfolioApp]) -> some View {
        let counts = Dictionary(grouping: cards.compactMap(\.stage), by: { $0 }).mapValues(\.count)
        let stages = AppStage.allCases.filter { (counts[$0] ?? 0) > 0 }
        if !stages.isEmpty {
            let ui = model.portfolioUI
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    pill(String(localized: "All"), count: cards.count, color: .accentColor, on: ui.stage == nil) { ui.stage = nil }
                    ForEach(stages, id: \.self) { stage in
                        pill(stage.title, count: counts[stage] ?? 0, color: PortfolioStageChip.color(stage), on: ui.stage == stage) {
                            ui.stage = ui.stage == stage ? nil : stage
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.bottom, size * 0.6)
        }
    }

    private func pill(_ title: String, count: Int, color: Color, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.snappy(duration: 0.2), action) }) {
            HStack(spacing: 5) {
                Text(verbatim: title)
                Text(verbatim: "\(count)").monospacedDigit().opacity(0.7)
            }
            .font(.system(size: size * 0.85, weight: on ? .semibold : .medium))
            .foregroundStyle(on ? Color.white : color)
            .padding(.horizontal, size * 0.7).padding(.vertical, size * 0.28)
            .background(on ? color : color.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func appList(_ cards: [PortfolioApp], now: Date) -> some View {
        if cards.isEmpty {
            PortfolioEmpty(size: size, symbol: "square.grid.2x2", title: String(localized: "No apps yet"),
                           text: String(localized: "Put your app projects in a group named \"Apps\" in the sidebar, or let a session fill a card with claudedeck app set PROJECT."))
        } else {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                if index > 0 { Divider().padding(.leading, size * 3.2) }
                PortfolioRow(app: card, size: size, now: now)
            }
        }
    }

    // MARK: Waiting on you

    /// Above the apps: what waits on the owner, oldest first, with each row's own action
    /// (Open / Reply / Done); the rest are one click away.
    private func waitingSummary(_ items: [OwnerWaitItem], cards: [PortfolioApp], now: Date) -> some View {
        let shown = 4
        let cardIDs = Set(cards.map(\.projectID))
        let overdue = model.portfolioOverdueCount
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "bell.badge").foregroundStyle(.orange)
                Text("Waiting on you (\(items.count))").font(.system(size: size * 1.05, weight: .semibold))
                if overdue > 0 {
                    Text("\(overdue) overdue").font(.system(size: size * 0.85, weight: .medium)).foregroundStyle(.orange)
                }
                Spacer()
                if items.count > shown {
                    Button("Show All") { model.portfolioUI.filter = .owner }
                        .buttonStyle(.link)
                        .font(.system(size: size * 0.85))
                }
            }
            .padding(.bottom, size * 0.4)
            ForEach(Array(items.prefix(shown).enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, size * 2.4) }
                OwnerWaitRow(item: item, size: size, now: now, overdueDays: model.portfolio.reminders.days,
                             hasCard: item.projectID.map(cardIDs.contains) ?? false)
            }
        }
        .padding(.horizontal, size)
        .padding(.vertical, size * 0.8)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, size * 1.1)
    }

    @ViewBuilder
    private func ownerList(_ items: [OwnerWaitItem], cards: [PortfolioApp], now: Date) -> some View {
        if items.isEmpty {
            PortfolioEmpty(size: size, symbol: "checkmark.circle", title: String(localized: "Nothing waits on you"),
                           text: String(localized: "Decisions, inbox posts that need you and waits on you show up here, oldest first."))
        } else {
            Text("Oldest first. Waiting \(model.portfolio.reminders.days) days or more: orange, and in the daily reminder.")
                .font(.system(size: size * 0.85))
                .foregroundStyle(.secondary)
                .padding(.bottom, 10)
            let cardIDs = Set(cards.map(\.projectID))
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, size * 2.4) }
                OwnerWaitRow(item: item, size: size, now: now, overdueDays: model.portfolio.reminders.days,
                             hasCard: item.projectID.map(cardIDs.contains) ?? false)
            }
        }
    }
}

// MARK: Rows

/// A letter in a colored circle: the project's mark (projects have no icons of their own).
struct PortfolioMonogram: View {
    let name: String
    let size: Double

    var body: some View {
        let letter = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
        Text(letter)
            .font(.system(size: size * 1.1, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size * 2.3, height: size * 2.3)
            .background(Self.color(for: name).gradient, in: RoundedRectangle(cornerRadius: size * 0.6, style: .continuous))
    }

    static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .mint, .cyan, .brown]

    static func color(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[sum % palette.count]
    }
}

/// The stage as a small colored word.
struct PortfolioStageChip: View {
    let stage: AppStage
    let size: Double

    var body: some View {
        Text(stage.title)
            .font(.system(size: size * 0.75, weight: .semibold))
            .foregroundStyle(Self.color(stage))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Self.color(stage).opacity(0.13), in: Capsule())
    }

    static func color(_ stage: AppStage) -> Color {
        switch stage {
        case .dev: .blue
        case .review: .orange
        case .live: .green
        case .paused: .secondary
        case .stopped: .red
        }
    }
}

/// One app in the list: name, stage, status, what it does, store and numbers, what it waits on.
struct PortfolioRow: View {
    @Environment(AppModel.self) private var model
    let app: PortfolioApp
    let size: Double
    let now: Date

    var body: some View {
        let status = model.deck.project(app.projectID)?.status
        HStack(alignment: .top, spacing: size * 0.9) {
            PortfolioMonogram(name: app.project, size: size)
            VStack(alignment: .leading, spacing: size * 0.35) {
                HStack(spacing: 8) {
                    Text(app.project).font(.system(size: size * 1.15, weight: .semibold))
                    if let stage = app.stage { PortfolioStageChip(stage: stage, size: size) }
                    if let status {
                        Text(status.text).font(.system(size: size * 0.85))
                            .foregroundStyle(ProjectStatusBadge.color(status.tone))
                            .lineLimit(1)
                            .help(ProjectStatusBadge.tooltip(status, now: now))
                    }
                    Spacer(minLength: 0)
                }
                if let description = app.description {
                    Text(description).font(.system(size: size)).foregroundStyle(.primary.opacity(0.85))
                } else if app.isBlank {
                    Text("No details yet: a session fills them with claudedeck app set.")
                        .font(.system(size: size * 0.9)).foregroundStyle(.tertiary)
                }
                PortfolioFacts(app: app, size: size)
                let open = app.openWaits
                if !open.isEmpty {
                    VStack(alignment: .leading, spacing: size * 0.3) {
                        ForEach(open) { wait in PortfolioWaitLine(wait: wait, size: size, now: now, overdueDays: model.portfolio.reminders.days) }
                    }
                    .padding(.top, 2)
                }
                if !app.notes.isEmpty {
                    Text(app.notes).font(.system(size: size * 0.9)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, size * 0.9)
        .contentShape(Rectangle())
        .onTapGesture { model.portfolioUI.selected = app.projectID }
        .help("Show the card")
    }
}

/// "Store: 1.2 in review · v1.2" and "1840 downloads · $412 · last 28 days".
struct PortfolioFacts: View {
    @Environment(AppModel.self) private var model
    let app: PortfolioApp
    let size: Double

    var body: some View {
        let store = [app.store, app.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · ")
        let disk = model.deck.project(app.projectID).flatMap { DiskController.shared.disk(of: $0) }
        let diskText = disk.map(DiskController.text) ?? ""
        if !store.isEmpty || Portfolio.metricsText(app) != nil || !diskText.isEmpty {
            HStack(spacing: 14) {
                if !store.isEmpty {
                    Label(store, systemImage: "bag").labelStyle(.titleAndIcon)
                }
                if let metrics = Portfolio.metricsText(app) {
                    Label(metrics, systemImage: "chart.line.uptrend.xyaxis")
                }
                if let disk, !diskText.isEmpty {
                    Label(diskText, systemImage: "internaldrive")
                        .foregroundStyle(disk.isOver(model.deck.settings.load) ? Color.orange : Color.secondary)
                }
            }
            .font(.system(size: size * 0.85))
            .foregroundStyle(.secondary)
        }
    }
}

/// A wait in a card: who, what, how long, and its decision or message.
struct PortfolioWaitLine: View {
    @Environment(AppModel.self) private var model
    let wait: PortfolioWait
    let size: Double
    let now: Date
    let overdueDays: Int

    var body: some View {
        let days = Portfolio.ageDays(since: wait.since, now: now)
        let late = wait.on == .owner && days >= overdueDays
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(Self.color(wait.on)).frame(width: size * 0.45, height: size * 0.45)
            Text(wait.on.title).font(.system(size: size * 0.9, weight: .semibold)).foregroundStyle(Self.color(wait.on))
            Text(wait.text).font(.system(size: size * 0.9)).lineLimit(2)
            Text("· " + Portfolio.ageText(since: wait.since, now: now)).font(.system(size: size * 0.85))
                .foregroundStyle(late ? Color.orange : Color.secondary)
            if let ref = wait.ref { PortfolioRefLink(ref: ref, size: size) }
        }
    }

    static func color(_ party: WaitParty) -> Color {
        switch party {
        case .owner: .orange
        case .apple: .blue
        case .supplier: .purple
        case .agent: .teal
        }
    }
}

/// A decision or inbox message id that opens it (Your Decisions, the Owner Inbox).
struct PortfolioRefLink: View {
    @Environment(AppModel.self) private var model
    let ref: String
    let size: Double

    var body: some View {
        Button {
            Self.open(ref, model: model)
        } label: {
            Label(ref.hasPrefix("d_") ? String(localized: "Decision") : String(localized: "Message"),
                  systemImage: ref.hasPrefix("d_") ? "signpost.right.and.left" : "tray")
                .font(.system(size: size * 0.8, weight: .medium))
        }
        .buttonStyle(.link)
        .help(ref)
    }

    @MainActor static func open(_ ref: String, model: AppModel) {
        if ref.hasPrefix("d_") { model.showDecisions(ref) } else { model.showOwnerInbox(scrollTo: ref) }
    }
}

/// One thing waiting on the owner: what, which app, how long. A click on it shows the details
/// (the linked message or decision, who added it); Open / Respond goes to the linked item, Done
/// closes a wait.
struct OwnerWaitRow: View {
    @Environment(AppModel.self) private var model
    let item: OwnerWaitItem
    let size: Double
    let now: Date
    let overdueDays: Int
    let hasCard: Bool
    @State private var expanded = false
    @State private var replying = false

    var body: some View {
        let days = Portfolio.ageDays(since: item.since, now: now)
        let late = days >= overdueDays
        HStack(alignment: .top, spacing: size * 0.8) {
            Image(systemName: Self.symbol(item.kind))
                .font(.system(size: size * 1.05))
                .foregroundStyle(late ? Color.orange : Color.secondary)
                .frame(width: size * 1.6)
            VStack(alignment: .leading, spacing: size * 0.3) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.title).font(.system(size: size * 1.05, weight: .medium))
                            .lineLimit(expanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: size * 0.65, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? String(localized: "Collapse") : String(localized: "Show details"))
                HStack(spacing: 6) {
                    if !item.project.isEmpty {
                        if hasCard, let id = item.projectID {
                            Button(item.project) {
                                model.portfolioUI.selected = id
                            }
                            .buttonStyle(.link)
                        } else {
                            Text(item.project)
                        }
                        Text("·").foregroundStyle(.tertiary)
                    }
                    Text(Self.kindTitle(item.kind)).foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.tertiary)
                    Text(Portfolio.waitingText(since: item.since, now: now))
                        .foregroundStyle(late ? Color.orange : Color.secondary)
                        .fontWeight(late ? .semibold : .regular)
                }
                .font(.system(size: size * 0.85))
                if expanded { details }
                if replying {
                    PortfolioWriteField(size: size, placeholder: String(localized: "Your reply… (Return sends, Shift-Return for a new line)"),
                                        focusOnAppear: true) { text in
                        let error = sendReply(text)
                        if error == nil { replying = false }
                        return error
                    }
                    .padding(.top, size * 0.3)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if canReply {
                    Button(replying ? String(localized: "Cancel") : String(localized: "Reply")) {
                        withAnimation(.snappy(duration: 0.2)) { replying.toggle() }
                    }
                    .controlSize(.large)
                    .help(item.kind == .message ? String(localized: "Reply to the session that posted this; it is marked done")
                          : String(localized: "Write to the session that added this wait"))
                }
                if let ref = item.ref {
                    Button(ref.hasPrefix("d_") ? String(localized: "Respond") : String(localized: "Open")) {
                        PortfolioRefLink.open(ref, model: model)
                    }
                    .controlSize(.large)
                }
                if item.ref == nil, let session = creator {
                    // An older wait with nothing to open: the session that added it can say more.
                    Button("Go to Session") { model.revealInSidebar(session) }
                        .controlSize(.large)
                        .help("Show the session that added this")
                }
                // Done everywhere except a decision (that one is answered): an inbox message is
                // marked done (its folded wait closes with it), a wait is closed.
                if item.kind == .message {
                    Button("Done") { _ = model.setInboxDone(item.id, true) }
                        .controlSize(.large)
                        .help("This no longer waits on you")
                } else if let wait = waitID {
                    Button("Done") { model.setPortfolioWaitDone(wait, true) }
                        .controlSize(.large)
                        .help("This no longer waits on you")
                }
            }
        }
        .padding(.vertical, size * 0.75)
    }

    /// A message whose session can still be reached, or a wait (to its creator or its project).
    private var canReply: Bool {
        switch item.kind {
        case .message: model.inbox.message(item.id).map { model.inboxReplyBlocker($0) == nil } ?? false
        case .wait: true
        case .decision: false
        }
    }

    private func sendReply(_ text: String) -> String? {
        switch item.kind {
        case .message:
            model.replyToInbox(item.id, text: text, from: "in the Portfolio") ? nil : String(localized: "The reply couldn't be sent.")
        case .wait:
            model.replyToWait(item.id, text: text)
        case .decision:
            nil
        }
    }

    /// The wait behind the item: its own id, or the one folded into a decision or message.
    private var waitID: String? { item.kind == .wait ? item.id : item.waitID }

    /// The session that added the wait, while it still exists (by its name then).
    private var creator: UUID? {
        guard let name = wait?.createdBy else { return nil }
        return model.deck.sessions.first { $0.name == name }?.id
    }

    private var wait: PortfolioWait? {
        guard let id = waitID else { return nil }
        return model.portfolioCards.lazy.flatMap(\.waits).first { $0.id == id }
    }

    /// The linked message's or decision's text, and who added the wait when.
    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: size * 0.45) {
            if let ref = item.ref, ref.hasPrefix("d_"), let decision = model.decisions.decision(ref) {
                if decision.question != item.title {
                    Text(decision.question).font(.system(size: size * 0.95, weight: .semibold))
                }
                if let context = decision.context, !context.isEmpty {
                    InboxMarkdownView(markdown: context, size: size * 0.92, collapsible: true)
                }
                if !decision.options.isEmpty {
                    Text(decision.options.joined(separator: " · ")).font(.system(size: size * 0.88)).foregroundStyle(.secondary)
                }
            } else if let ref = item.ref, let message = model.inbox.message(ref) {
                if message.title != item.title {
                    Text(message.title).font(.system(size: size * 0.95, weight: .semibold))
                }
                if !message.body.isEmpty {
                    InboxMarkdownView(markdown: message.body, size: size * 0.92, collapsible: true)
                }
            } else if let ref = item.ref {
                Text("The linked item (\(ref)) is no longer in the inbox.").font(.system(size: size * 0.88)).foregroundStyle(.secondary)
            } else {
                Text("Added without a decision or message to open. Ask the session that added it, or mark it done.")
                    .font(.system(size: size * 0.88)).foregroundStyle(.secondary)
            }
            if let wait {
                let by = wait.createdBy.map { " · \($0)" } ?? ""
                Text(verbatim: wait.since.formatted(date: .abbreviated, time: .omitted) + by + " · " + wait.id)
                    .font(.system(size: size * 0.8)).foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
        .padding(.top, size * 0.3)
        .padding(.leading, size * 0.7)
        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
    }

    static func symbol(_ kind: OwnerWaitItem.Kind) -> String {
        switch kind {
        case .decision: "signpost.right.and.left"
        case .message: "tray.full"
        case .wait: "hourglass"
        }
    }

    static func kindTitle(_ kind: OwnerWaitItem.Kind) -> String {
        switch kind {
        case .decision: String(localized: "Decision")
        case .message: String(localized: "Inbox")
        case .wait: String(localized: "Waiting")
        }
    }
}

// MARK: Detail

/// One card in full: the facts, every open wait (with Done), the ones closed lately, and the
/// notes the owner can edit.
struct PortfolioDetail: View {
    @Environment(AppModel.self) private var model
    let app: PortfolioApp
    let size: Double
    let now: Date
    @State private var draft = ""
    @State private var editing = false

    var body: some View {
        let status = model.deck.project(app.projectID)?.status
        VStack(alignment: .leading, spacing: size * 1.1) {
            HStack(alignment: .center, spacing: size * 0.9) {
                PortfolioMonogram(name: app.project, size: size * 1.3)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(app.project).font(.system(size: size * 1.5, weight: .bold))
                        if let stage = app.stage { PortfolioStageChip(stage: stage, size: size) }
                    }
                    if let description = app.description {
                        Text(description).font(.system(size: size * 1.05)).foregroundStyle(.secondary)
                    }
                }
            }
            if let status {
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.text).font(.system(size: size, weight: .semibold)).foregroundStyle(ProjectStatusBadge.color(status.tone))
                    if let summary = status.summary { Text(summary).font(.system(size: size * 0.9)).foregroundStyle(.secondary) }
                }
            }
            facts
            section(String(localized: "Message")) {
                if let target = model.portfolioTarget(app.projectID) {
                    Text("To \(target.name)").font(.system(size: size * 0.85)).foregroundStyle(.secondary)
                    PortfolioWriteField(size: size, placeholder: String(localized: "Write to the project… (Return sends, Shift-Return for a new line)")) { text in
                        model.writeFromPortfolio(project: app.projectID, text: text)
                    }
                } else {
                    Text("This project has no Claude session to write to.").font(.system(size: size * 0.95)).foregroundStyle(.secondary)
                }
            }
            section(String(localized: "Waiting on")) {
                let open = app.openWaits
                if open.isEmpty {
                    Text("Nothing waiting.").font(.system(size: size * 0.95)).foregroundStyle(.secondary)
                }
                ForEach(open) { wait in
                    HStack(alignment: .firstTextBaseline) {
                        PortfolioWaitLine(wait: wait, size: size, now: now, overdueDays: model.portfolio.reminders.days)
                        Spacer(minLength: 8)
                        Button("Done") { model.setPortfolioWaitDone(wait.id, true) }
                    }
                }
                let closed = app.waits.filter(\.done).suffix(5)
                if !closed.isEmpty {
                    Text("Closed lately").font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(.tertiary).padding(.top, 6)
                    ForEach(Array(closed.reversed())) { wait in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "checkmark").foregroundStyle(.green)
                            Text(wait.on.title).fontWeight(.semibold)
                            Text(wait.text).strikethrough().lineLimit(1)
                            if let by = wait.doneBy { Text("· \(by)").foregroundStyle(.tertiary) }
                            Spacer(minLength: 8)
                            Button("Reopen") { model.setPortfolioWaitDone(wait.id, false) }.buttonStyle(.link)
                        }
                        .font(.system(size: size * 0.85))
                        .foregroundStyle(.secondary)
                    }
                }
            }
            section(String(localized: "Notes")) {
                if editing {
                    TextEditor(text: $draft)
                        .font(.system(size: size))
                        .frame(minHeight: size * 8)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button("Cancel") { editing = false }
                        Button("Save") {
                            model.setPortfolioNotes(app.projectID, text: draft)
                            editing = false
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines) == app.notes)
                    }
                } else {
                    if app.notes.isEmpty {
                        Text("No notes.").font(.system(size: size * 0.95)).foregroundStyle(.secondary)
                    } else {
                        Text(app.notes).font(.system(size: size)).textSelection(.enabled)
                    }
                    Button(app.notes.isEmpty ? String(localized: "Add Notes") : String(localized: "Edit Notes")) {
                        draft = app.notes
                        editing = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: size * 0.9))
                }
            }
            if let at = app.updatedAt {
                Text("Updated \(at.formatted(date: .abbreviated, time: .shortened))\(app.updatedBy.map { " · \($0)" } ?? "")")
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(.tertiary)
            }
        }
        .onChange(of: app.projectID) { editing = false }
    }

    @ViewBuilder
    private var facts: some View {
        let rows: [(String, String)] = [
            (String(localized: "Store"), app.store),
            (String(localized: "Version"), app.version),
            (String(localized: "Numbers"), Portfolio.metricsText(app)),
            (String(localized: "Disk"), model.deck.project(app.projectID).flatMap { DiskController.shared.disk(of: $0) }
                .map(DiskController.text).flatMap { $0.isEmpty ? nil : $0 }),
        ].compactMap { label, value in value.map { (label, $0) } }
        if !rows.isEmpty {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { label, value in
                    GridRow {
                        Text(label).foregroundStyle(.secondary)
                        Text(value).textSelection(.enabled)
                    }
                }
            }
            .font(.system(size: size))
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: size * 0.5) {
            Text(title).font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }
}

/// A text field that sends on Return (Shift- or Option-Return: a new line). `send` returns why it
/// didn't go, shown under it; the text clears once it went.
struct PortfolioWriteField: View {
    let size: Double
    let placeholder: String
    var focusOnAppear = false
    let send: (String) -> String?
    @State private var text = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
                            Text(placeholder).font(.system(size: max(12, size * 0.9)))
                                .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                        submit()
                        return .handled
                    }
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                }
                .buttonStyle(.borderless)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return)")
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { if focusOnAppear { focused = true } }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        error = send(trimmed)
        if error == nil { text = "" }
    }
}

struct PortfolioEmpty: View {
    let size: Double
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: size * 2.4)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: size * 1.2, weight: .semibold))
            Text(text).font(.system(size: size * 0.95)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

// MARK: Sidebar

/// Above the sidebar's waiting tray, beside Your Decisions and the Owner Inbox: the Portfolio
/// with the number of items waiting on the owner past the reminder threshold.
struct PortfolioTray: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Plain waits only: decisions and inbox messages have their own badges.
        let overdue = model.portfolioWaitOverdueCount
        let waiting = model.portfolioWaitItems.count
        VStack(spacing: 0) {
            Divider()
            Button { model.showPortfolio(waitingOnYou: !model.ownerWaitItems.isEmpty) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2").foregroundStyle(overdue > 0 ? Color.orange : Color.secondary)
                    Text("Portfolio").sidebarFont(.callout, weight: .semibold)
                    Spacer()
                    // Plain waits on the owner; orange once one is overdue.
                    if waiting > 0 {
                        Text("\(waiting)").sidebarFont(.caption, weight: .bold).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 1)
                            .background(overdue > 0 ? Color.orange : Color.secondary, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .sidebarRowPadding(7)
            .help(overdue > 0 ? String(localized: "\(overdue) items have waited on you \(model.portfolio.reminders.days) days or more (⌘⇧P)")
                  : waiting > 0 ? String(localized: "\(waiting) items wait on you (⌘⇧P)")
                  : String(localized: "Your apps and what waits on you (⌘⇧P)"))
        }
        .background(.bar)
    }
}

// MARK: Settings

/// Settings › Notifications: the Portfolio's daily reminder.
struct PortfolioReminderSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let reminders = model.portfolio.reminders
        Toggle("Daily reminder of what waits on you", isOn: Binding(get: { reminders.enabled }, set: { on in model.setPortfolioReminders { $0.enabled = on } }))
        Stepper(value: Binding(get: { reminders.days }, set: { days in model.setPortfolioReminders { $0.days = days } }),
                in: PortfolioReminderSettings.dayRange) {
            Text("Remind after \(reminders.days) days")
        }
        DatePicker("Time", selection: Binding(get: {
            Calendar.current.date(bySettingHour: reminders.hour, minute: reminders.minute, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            model.setPortfolioReminders { $0.hour = parts.hour ?? 10; $0.minute = parts.minute ?? 0 }
        }), displayedComponents: .hourAndMinute)
        .disabled(!reminders.enabled)
        Text("Items in Portfolio › Waiting on you (decisions, inbox posts that need you, waits on you) older than this come back once a day as one notification, on this Mac and on paired phones. The Portfolio row shows how many.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
