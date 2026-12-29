import ClaudeDeckCore
import SwiftUI

/// One light line above the inbox conversation: the title, "N open" (a toggle for what
/// waits on the owner), the search field while searching (⌘F; Esc clears), and one menu for the
/// filters (All / Open / Unread / Done, also as a picker in the line itself; a project with its unread count) and the display (text size,
/// message width).
struct InboxHeader: View {
    @Environment(AppModel.self) private var model
    /// Every entry (not filtered): the counts.
    let all: [InboxTimelineEntry]
    /// ⌘F opens the search (the inbox is what's in front).
    let findKey: Bool
    @State private var showOpen = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let ui = model.inboxUI
        let project = model.inboxEffectiveFilter.project
        let open = InboxQuery.openItems(
            messages: model.inbox.messages.filter { project.isEmpty || $0.project.caseInsensitiveCompare(project) == .orderedSame },
            decisions: model.decisions.decisions.filter { project.isEmpty || $0.project.caseInsensitiveCompare(project) == .orderedSame })
        HStack(spacing: 12) {
            Text("Owner Inbox").font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
            // Narrow (Both mode): "This Project" drops the name, then the count's words.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { projectScope(named: true); scopePicker; openButton(open, short: false) }
                HStack(spacing: 12) { projectScope(named: false); scopePicker; openButton(open, short: false) }
                HStack(spacing: 8) { projectScope(named: false); scopePicker; openButton(open, short: true) }
                HStack(spacing: 8) { projectScope(named: false); openButton(open, short: true) }
            }
            Spacer(minLength: 8)
            if ui.searching {
                TextField("Search titles and texts", text: Binding(get: { ui.filter.search }, set: { ui.filter.search = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onExitCommand { closeSearch() }
            } else {
                Button { openSearch() } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Search (⌘F)")
            }
            filterMenu
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // ⌘F (the app's key monitor, while the inbox is in front) asks for the field.
        .onChange(of: ui.searchFocus) {
            guard findKey || ui.searching else { return }
            searchFocused = true
        }
    }

    /// "N open": a toggle that narrows the conversation to what waits on the owner (the
    /// "Waiting on You" scope) and back to everything, as on the phone. The list of those items
    /// stays one right-click away.
    @ViewBuilder
    private func openButton(_ open: [InboxOpenItem], short: Bool) -> some View {
        let ui = model.inboxUI
        let active = ui.filter.scope == .open
        if !open.isEmpty || active {
            Button { ui.filter.scope = active ? .all : .open } label: {
                Group {
                    if short { Text(verbatim: "\(open.count)") } else { Text("\(open.count) open") }
                }
                .font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 2)
                .foregroundStyle(active ? Color.white : Color.orange)
                .background(Capsule().fill(active ? Color.orange : Color.orange.opacity(0.14)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(active ? String(localized: "Show everything") : String(localized: "Show only what waits on you"))
            .accessibilityAddTraits(active ? .isSelected : [])
            .contextMenu {
                if !open.isEmpty { Button("List What Waits on You…") { showOpen = true } }
            }
            .popover(isPresented: $showOpen, arrowEdge: .bottom) { openList(open) }
        }
    }

    private func openSearch() {
        model.inboxUI.searching = true
        searchFocused = true
    }

    private func closeSearch() {
        model.inboxUI.filter.search = ""
        model.inboxUI.searching = false
    }

    private func openList(_ items: [InboxOpenItem]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    Button {
                        showOpen = false
                        // Nothing narrowing the conversation may hide it.
                        model.inboxUI.filter = InboxFilter()
                        model.inboxUI.searching = false
                        model.revealOutsideCurrentProject(item.id)
                        model.inboxUI.scrollRequest = InboxScrollRequest(id: item.id)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: item.isDecision ? "signpost.right.and.left" : "circle.fill")
                                .font(.system(size: item.isDecision ? 11 : 6))
                                .foregroundStyle(.orange)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text("\(item.origin) · \(item.date, format: .relative(presentation: .numeric))")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .frame(width: 360)
        .frame(maxHeight: 420)
    }

    /// This Project | All Projects: "This Project" follows the selected session's project.
    private func projectScope(named: Bool) -> some View {
        let ui = model.inboxUI
        let current = named ? model.inboxCurrentProject : nil
        return Picker("", selection: Binding(get: { ui.followCurrentProject },
                                             set: { ui.followCurrentProject = $0; if $0 { ui.filter.project = "" } })) {
            Text(verbatim: current.map { String(localized: "This Project") + " · " + $0 } ?? String(localized: "This Project")).tag(true)
            Text("All Projects").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.regular)
        .fixedSize()
        .help(model.inboxCurrentProject.map { String(localized: "This Project") + " · " + $0 }
              ?? String(localized: "Select a session: its project's messages show."))
    }

    /// All / Waiting on You / Unread / Done, right in the header (also in the filter menu);
    /// combines with the project scope. Kept per user (OwnerInboxUIState.scopeKey).
    private var scopePicker: some View {
        let ui = model.inboxUI
        return Picker("Show", selection: Binding(get: { ui.filter.scope }, set: { ui.filter.scope = $0 })) {
            InboxScopeOptions()
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help("Show")
    }

    private var filterMenu: some View {
        let ui = model.inboxUI
        let projects = InboxQuery.projects(messages: model.inbox.messages, decisions: model.decisions.decisions)
        let unread = InboxQuery.unreadByProject(all, seenUntil: model.inbox.seenUntil)
        return Menu {
            Picker("Show", selection: Binding(get: { ui.filter.scope }, set: { ui.filter.scope = $0 })) {
                InboxScopeOptions()
            }
            .pickerStyle(.inline)
            Picker("Project", selection: Binding(get: { ui.followCurrentProject ? "" : ui.filter.project },
                                                 set: { ui.filter.project = $0; ui.followCurrentProject = false })) {
                Text("All Projects").tag("")
                ForEach(projects, id: \.self) { project in
                    let count = unread[project] ?? 0
                    Text(verbatim: count > 0 ? "\(project) (\(count))" : project).tag(project)
                }
            }
            .pickerStyle(.inline)
            Divider()
            InboxDisplayMenu()
        } label: {
            Image(systemName: ui.filter.isNarrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Filter and view")
    }
}

/// A project's name as a tinted pill: in the inbox every message and decision leads with it,
/// so which project speaks is clear at a glance. The tint is the project's dashboard color
/// (its place in the sidebar), a stable one from the name when it's no longer in the deck.
struct InboxProjectTag: View {
    @Environment(AppModel.self) private var model
    let project: String
    let size: Double

    var body: some View {
        let color = tint
        Text(verbatim: project)
            .font(.system(size: size * 0.82, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, size * 0.5)
            .padding(.vertical, size * 0.12)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }

    private var tint: Color {
        if let match = model.deck.projects.first(where: { $0.name.caseInsensitiveCompare(project) == .orderedSame }) {
            return model.dashboardColor(project: match.id)
        }
        let hash = project.lowercased().unicodeScalars.reduce(5381) { ($0 &* 33 &+ Int($1.value)) & 0x7fffffff }
        return DashboardStyle.projectPalette[hash % DashboardStyle.projectPalette.count]
    }
}

/// The inbox's scope choices, the same on the header picker and in the filter menu, in the
/// phone menu's order (All, Waiting on You, Unread) plus Done.
struct InboxScopeOptions: View {
    var body: some View {
        Text("All").tag(InboxFilter.Scope.all)
        Text("Waiting on You").tag(InboxFilter.Scope.open)
        Text("Unread").tag(InboxFilter.Scope.unread)
        Text("Done").tag(InboxFilter.Scope.done)
    }
}
