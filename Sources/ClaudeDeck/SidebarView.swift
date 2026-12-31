import ClaudeDeckCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sidebar.inactiveExpanded", store: .windowState) private var inactiveExpanded = true
    @AppStorage("sidebar.filter", store: .windowState) private var filter: SidebarFilter = .all
    @State private var layoutController = SidebarLayoutController()
    @State private var sidebarHeight: CGFloat = 600
    @AppStorage(SidebarStyle.scaleKey) private var textScale = 0
    /// Bumped when a session row goes away: the list is rebuilt instead of reshaped (see `list`).
    @State private var rebuild = 0
    @AppStorage(SidebarStyle.densityKey) private var density = 0
    /// The search field above the list: while it has text, the list shows the matches instead.
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let latest = model.sidebarLayout(filter: filter)
        // Rows only move when the user caused it or isn't pointing at the sidebar (LayoutGate).
        let layout = layoutController.shown ?? latest
        let waiting = model.waitingSessions
        let agentGroups = model.agentTreeGroups
        let searching = !SidebarSearch.words(query).isEmpty
        ScrollViewReader { proxy in
            list(layout)
                // While searching only the matches show: the list (an AppKit table that can draw
                // over SwiftUI content) is hidden, not left under the results.
                .opacity(searching ? 0 : 1)
                .allowsHitTesting(!searching)
                .onChange(of: latest, initial: true) { _, value in
                    layoutController.offer(value, userActionAt: model.lastUserLayoutAction)
                }
                .onChange(of: Set(layout.sessionsInProject.values.joined())) { old, new in
                    guard !old.subtracting(new).isEmpty else { return }
                    rebuild += 1
                    // A fresh list starts at the top: back to the session on screen.
                    if let id = model.selectedSessionID, new.contains(id) {
                        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                    }
                }
                // ServerPlan rows under a project going away (setting off, project gone from the
                // panel): same as a removed session, a fresh list rather than a reshaped one.
                .onChange(of: ServerPlanController.shared.projectRowIDs) { old, new in
                    if !old.subtracting(new).isEmpty { rebuild += 1 }
                }
                .onChange(of: model.sidebarReveal) { _, request in
                    guard let request else { return }
                    reveal(request.id, proxy: proxy, latest: latest)
                }
        }
        .overlay {
            if searching {
                SidebarSearchResults(query: query) { query = "" }
                    .sidebarStyle(scale: textScale, density: density)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { filterBar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Waiting tray above the footer, outside the list: it only shortens the list, never
            // pushes its rows around.
            VStack(spacing: 0) {
                // Always there while sessions can ask (past ones stay reachable to look at or change).
                if model.deck.settings.sessionCLIEnabled || model.approvals.pendingCount > 0 {
                    PendingApprovalsTray()
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                // Decisions wait in their own place (their cards show in the inbox too).
                if model.deck.settings.sessionCLIEnabled || model.decisions.pendingCount > 0 {
                    PendingDecisionsTray()
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.deck.settings.sessionCLIEnabled || model.inboxBadgeCount > 0 {
                    OwnerInboxTray()
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                // Your apps and what waits on you (the badge: items past the reminder threshold).
                if model.deck.settings.sessionCLIEnabled || !model.portfolioCards.isEmpty {
                    PortfolioTray()
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.deck.settings.simulators {
                    SimulatorsTray()
                        .sidebarStyle(scale: textScale, density: density)
                }
                if !agentGroups.isEmpty {
                    AgentsOverviewTray(running: model.cliRunningStarted)
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !model.pendingAgents.isEmpty {
                    PendingAgentsTray()
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !waiting.isEmpty {
                    WaitingTray(sessions: waiting, maxHeight: sidebarHeight * 0.4)
                        .sidebarStyle(scale: textScale, density: density)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                LoadTray()
                    .sidebarStyle(scale: textScale, density: density)
                UsageMeterFooter()
                AntigravityUsageFooter()
                CodexUsageFooter()
                footer
            }
            .animation(.snappy(duration: 0.3), value: waiting.isEmpty)
            .animation(.snappy(duration: 0.3), value: model.pendingAgents.isEmpty)
            .animation(.snappy(duration: 0.3), value: model.inboxBadgeCount == 0)
            .animation(.snappy(duration: 0.3), value: model.decisions.pendingCount == 0)
            .animation(.snappy(duration: 0.3), value: model.approvals.pendingCount == 0)
            .animation(.snappy(duration: 0.3), value: agentGroups.isEmpty)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarHeight = $0 }
        // The whole column (list, filter bar, tray) counts as "pointing at the sidebar".
        .onHover { layoutController.pointer(inside: $0) }
    }

    private func list(_ layout: SidebarLayout) -> some View {
        // Project header rows carry the project id as their tag: the list's own click handling
        // is the only reliable way to catch a click on a DisclosureGroup header.
        // The highlight is the last row the user clicked (project or session), not the terminal
        // that happens to be shown.
        List(selection: Binding(
            get: { model.sidebarSelection },
            set: { id in
                // Rows of the other Mac's sessions aren't local sessions: nothing to select.
                guard let id, model.remote.snapshot?.session(id) == nil || model.deck.session(id) != nil else { return }
                layoutController.click()
                if model.deck.project(id) != nil { model.openProject(id) } else { model.selectFromSidebar(id) }
            }
        )) {
            let pinned = layout.pinned.compactMap { model.deck.project($0) }
            if !pinned.isEmpty {
                Section("Pinned") {
                    ForEach(pinned.map { (layout.rowKey(.project($0.id)), $0) }, id: \.0) { ProjectEntry(project: $0.1, layout: layout) }
                }
            }
            // Active: projects and groups with a running terminal, in the order they became active.
            // Status changes never reorder them; the status shows in place.
            Section {
                ForEach(layout.active.map(layout.rowKey), id: \.self) { SidebarItemView(item: $0.item, layout: layout) }
                if layout.active.isEmpty {
                    Text(layout.filter == .waiting ? "Nothing is waiting for you" : "No running sessions")
                        .font(.callout).foregroundStyle(.tertiary)
                }
            } header: {
                HStack(spacing: 4) {
                    Text("Active")
                    Text("\(layout.active.count)").foregroundStyle(.tertiary)
                    Spacer()
                    Menu {
                        Button("Add Project…") { model.presentAddProject() }
                        Button("New Group…") {
                            if let name = TextPrompt.ask(title: String(localized: "New Group"), placeholder: String(localized: "Group name")) {
                                model.mutate { $0.addGroup(name: name) }
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add project / new group")
                }
            }
            if model.deck.settings.remoteClient {
                RemoteSidebarSection(filter: layout.filter)
            }
            // Inactive: everything else in its saved order, collapsible like an accordion.
            // Hidden while a filter is on (nothing there is waiting or working).
            if layout.filter == .all {
                Section(isExpanded: $inactiveExpanded) {
                    ForEach(layout.inactive.map(layout.rowKey), id: \.self) { SidebarItemView(item: $0.item, layout: layout) }
                } header: {
                    HStack(spacing: 4) {
                        Text("Inactive")
                        Text("\(layout.inactive.count)").foregroundStyle(.tertiary)
                    }
                }
            }
            // Servers last: opened and closed from its header (or View › Show/Hide Servers).
            if ServerPlanController.shared.isConfigured, layout.filter == .all {
                ServerPlanSidebarSection()
            }
        }
        .listStyle(.sidebar)
        .sidebarStyle(scale: textScale, density: density)
        // A filter switch adds or drops whole sections and most rows at once; diffing that inside
        // the NSTableView jumbled the rows and could raise a constraint exception during layout.
        // A fresh list per filter sidesteps it. Same after a session is removed: reshaping the
        // rows in place (a project going from header + sessions to one row, or a row leaving a
        // section) left the removed row drawn over the others, so the list starts over then.
        .id("\(layout.filter)-\(rebuild)")
        // Rows moving between sections (Active ↔ Inactive) land at once: an animated move while
        // row heights also change left a stale copy drawn over the next row.
        .transaction(value: layout) { $0.animation = nil }
        // ServerPlan's refresh loop and sheets (not on the Servers header, which may not be drawn).
        .modifier(ServerPlanSidebarSupport())
    }

    private var filterBar: some View {
        VStack(spacing: 0) {
            searchField
            attentionPicker
        }
    }

    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search sessions and projects", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onExitCommand { query = ""; searchFocused = false }
                .onSubmit {
                    // Return opens the first match.
                    if let first = model.sidebarSearchResults(query).first { model.openSidebarSearchResult(first); query = "" }
                }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Clear the search")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .background {
            // ⌥⌘F: to the search field from anywhere in the window.
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .hidden()
        }
        .help("Search sessions and projects by name, group or agent (⌥⌘F)")
    }

    private var attentionPicker: some View {
        let counts = model.sidebarCounts
        return Picker("Show", selection: Binding(
            get: { filter },
            set: { value in
                model.noteUserLayoutAction()
                filter = value
            }
        )) {
            Text("All").tag(SidebarFilter.all)
            Text("Waiting \(counts.waiting)").tag(SidebarFilter.waiting)
            Text("Working \(counts.working)").tag(SidebarFilter.working)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .help("Show all projects, only sessions waiting for you, or only working sessions")
    }

    private var footer: some View {
        HStack {
            Button {
                model.presentAddProject()
            } label: {
                Label("Add Project", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            if model.deck.settings.simulators {
                Button { model.showSimulators() } label: { Image(systemName: "iphone") }
                    .buttonStyle(.borderless)
                    .help("Simulators (File › Simulators…)")
            }
            Button { model.showAutomations() } label: { Image(systemName: "clock.arrow.circlepath") }
                .buttonStyle(.borderless)
                .help("Automations — scheduled prompts")
            Button { model.showInbox() } label: { Image(systemName: "tray") }
                .buttonStyle(.borderless)
                .help("GitHub Inbox — open issues and pull requests")
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings — auto-resume, /compact, notifications (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// ⌘J / tray click: make sure the row is listed (a filter may hide it), then scroll to it.
    private func reveal(_ id: UUID, proxy: ScrollViewProxy, latest: SidebarLayout) {
        if filter != .all, !latest.sessionsInProject.values.contains(where: { $0.contains(id) }) {
            filter = .all
        }
        layoutController.offer(model.sidebarLayout(filter: filter), userActionAt: model.lastUserLayoutAction)
        Task { @MainActor in
            // Let the expanded project / group and the applied layout render first. No animation:
            // an animated scroll while the table still inserts the opened rows crashed AppKit
            // (NSTableRowData constraint update, 0.6.110, a session opened from search).
            try? await Task.sleep(for: .milliseconds(250))
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { proxy.scrollTo(id, anchor: .center) }
        }
    }
}

/// Holds the sidebar's rows steady: new layouts go through a `LayoutGate`, which applies them
/// at once after a user action and otherwise waits until the pointer has left the sidebar.
@MainActor
@Observable
final class SidebarLayoutController {
    private(set) var shown: SidebarLayout?
    @ObservationIgnored private var gate: LayoutGate<SidebarLayout>?
    @ObservationIgnored private var retry: Task<Void, Never>?

    func offer(_ latest: SidebarLayout, userActionAt: Date) {
        guard var next = gate else {
            gate = LayoutGate(latest)
            publish()
            return
        }
        next.userAction(at: userActionAt)
        next.offer(latest, at: Date())
        gate = next
        publish()
        scheduleRetry()
    }

    func pointer(inside: Bool) {
        gate?.pointer(inside: inside, at: Date())
        if !inside { scheduleRetry() }
    }

    func click() { gate?.click(at: Date()) }

    private func publish() {
        if shown != gate?.shown { shown = gate?.shown }
    }

    /// While a layout is held back, check every so often whether it may be applied.
    private func scheduleRetry() {
        guard gate?.pending != nil, retry == nil else { return }
        retry = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self else { return }
                self.gate?.tick(at: Date())
                self.publish()
                if self.gate?.pending == nil {
                    self.retry = nil
                    return
                }
            }
        }
    }
}

/// A top-level entry of the Active / Inactive sections.
struct SidebarItemView: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    let layout: SidebarLayout

    var body: some View {
        switch item {
        case .project(let id):
            if let project = model.deck.project(id) { ProjectEntry(project: project, layout: layout) }
        case .group(let id):
            if let group = model.deck.groups.first(where: { $0.id == id }) {
                GroupRow(group: group, projects: (layout.projectsInGroup[id] ?? []).compactMap { model.deck.project($0) }, layout: layout)
            }
        }
    }
}

/// A project as one row (its only session) or as a header with its sessions.
struct ProjectEntry: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let layout: SidebarLayout

    var body: some View {
        let sessions = (layout.sessionsInProject[project.id] ?? []).compactMap { model.deck.session($0) }
        // Its ServerPlan projects (same folder or a subfolder), only in the unfiltered list.
        let serverProjects = layout.filter == .all ? ServerPlanController.shared.serverProjects(under: project.id) : []
        if layout.compact.contains(project.id), let session = sessions.first {
            CompactProjectRow(project: project, session: session)
            // A one-row project has no children: its server projects follow it, indented.
            if !serverProjects.isEmpty {
                ServerPlanProjectRows(projects: serverProjects).padding(.leading, 18)
            }
        } else {
            ProjectRow(project: project, sessions: sessions, serverProjects: serverProjects)
        }
    }
}

struct GroupRow: View {
    @Environment(AppModel.self) private var model
    let group: ProjectGroup
    let projects: [Project]
    let layout: SidebarLayout
    @State private var pickingProjects = false

    var body: some View {
        // Only the user opens or closes a group (opening it by itself would move rows under the
        // pointer); the badges show what's going on inside while it's closed.
        DisclosureGroup(isExpanded: Binding(
            get: { !group.collapsed },
            set: { expanded in model.mutate { $0.updateGroup(group.id) { $0.collapsed = !expanded } } }
        )) {
            ForEach(projects.map { (layout.rowKey(.project($0.id)), $0) }, id: \.0) { ProjectEntry(project: $0.1, layout: layout) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(GroupPalette.color(group.colorIndex)).frame(width: 8, height: 8)
                Text(group.name).fontWeight(.medium)
                Spacer()
                AggregateBadge(sessionIDs: model.deck.projects.filter { $0.groupID == group.id && !$0.pinned }
                    .flatMap { model.deck.sessions(in: $0.id).map(\.id) })
                Text("\(projects.count)").sidebarFont(.caption).foregroundStyle(.tertiary)
                Menu {
                    Button("Add Project to This Group…") { model.presentAddProject(toGroup: group.id) }
                    Button("Choose Projects…") { pickingProjects = true }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add projects to the group")
            }
            .contextMenu { GroupMenu(group: group, pickingProjects: $pickingProjects) }
            .sheet(isPresented: $pickingProjects) { GroupProjectsSheet(group: group) }
            // Only the title row is tinted (on the DisclosureGroup it would tint every child row).
            .listRowBackground(
                RoundedRectangle(cornerRadius: 6)
                    .fill(GroupPalette.color(group.colorIndex).opacity(0.16))
                    .padding(.horizontal, 4)
            )
        }
    }
}

struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project
    /// The sessions to list (the sidebar filter may hide some).
    let sessions: [DeckSession]
    /// Its ServerPlan projects, listed after the sessions.
    var serverProjects: [ServerPlanProject] = []
    @State private var showResume = false

    var body: some View {
        let all = model.deck.sessions(in: project.id)
        let active = all.contains { model.terminals.isRunning($0.id) }
        // Projects without a running session start collapsed; with one, the saved state applies.
        // Only the user opens or closes it (the waiting tray lists sessions that need them).
        DisclosureGroup(isExpanded: Binding(
            get: { active ? !project.collapsed : model.idleExpandedProjects.contains(project.id) },
            set: { expanded in
                model.noteUserLayoutAction()
                if active {
                    model.mutate { $0.updateProject(project.id) { $0.collapsed = !expanded } }
                } else {
                    if expanded { model.idleExpandedProjects.insert(project.id) } else { model.idleExpandedProjects.remove(project.id) }
                }
            }
        )) {
            ForEach(sessions) { session in
                SessionRow(session: session).tag(session.id)
            }
            ServerPlanProjectRows(projects: serverProjects)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: project.pinned ? "pin.fill" : "folder")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(project.name).fontWeight(.medium).lineLimit(1)
                if project.isShared { SharedAgentBadge() }
                if let status = project.status { ProjectStatusBadge(status: status) }
                ProjectDiskBadge(project: project)
                Spacer(minLength: 4)
                if project.collapsed || !active { AggregateBadge(sessionIDs: all.map(\.id)) }
                // One "+" with every way to start something in this project.
                Menu {
                    NewSessionItems(project: project, showResume: $showResume)
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New Claude session or terminal")
            }
            .help(project.path)
            .contentShape(Rectangle())
            .contextMenu { ProjectMenu(project: project, showResume: $showResume) }
        }
        .tag(project.id)
        .sheet(isPresented: $showResume) { ResumeSheet(project: project) }
    }
}

/// A project with a single session, as one row: the session's status with the project's name.
/// Its context menu has the session's items and the project's under "Project".
struct CompactProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project
    let session: DeckSession
    @State private var showResume = false

    var body: some View {
        let status = model.status(of: session.id)
        let unseen = model.isUnseenIdle(session.id)
        HStack(spacing: 8) {
            StatusDot(display: status.display, unseen: unseen)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if session.kind == .shell {
                        Image(systemName: session.terminalAgent?.systemImage ?? "apple.terminal").sidebarFont(.caption).foregroundStyle(.secondary)
                            .help(session.terminalAgent?.displayName ?? "")
                    }
                    Text(project.name).fontWeight(.medium).lineLimit(1)
                    if let extra = Self.extraName(session: session.name, project: project.name) {
                        Text(extra).sidebarFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if project.pinned {
                        Image(systemName: "pin.fill").sidebarFont(.caption2).foregroundStyle(.tertiary)
                    }
                    if project.isShared { SharedAgentBadge() }
                    if let projectStatus = project.status { ProjectStatusBadge(status: projectStatus) }
                    ProjectDiskBadge(project: project)
                    GitHubLinkBadge(session: session)
                    RemoteControlBadge(sessionID: session.id)
                    Spacer(minLength: 4)
                    Menu {
                        NewSessionItems(project: project, showResume: $showResume)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("New Claude session or terminal")
                    RowTime(date: status.updatedAt)
                }
                SessionStatusLine(session: session, status: status, unseen: unseen)
            }
        }
        .sidebarRowPadding(2)
        .flashOnStateChange(status.display)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedSessionID = session.id }
        .help(project.path)
        .contextMenu {
            SessionMenu(session: session)
            Divider()
            Menu("Project") { ProjectMenu(project: project, showResume: $showResume) }
        }
        .onDrag {
            model.draggedSessionID = session.id
            model.lastDraggedSessionID = session.id
            return NSItemProvider(object: session.id.uuidString as NSString)
        }
        .sheet(isPresented: $showResume) { ResumeSheet(project: project) }
        .tag(session.id)
        .id(session.id)
    }

    /// The session's name when it says more than the project's ("app · fix login" → "fix login");
    /// nil for the default names ("app", "app · 2").
    static func extraName(session: String, project: String) -> String? {
        guard session != project else { return nil }
        guard session.hasPrefix(project) else { return session }
        let rest = session.dropFirst(project.count).trimmingCharacters(in: CharacterSet(charactersIn: " ·-–—:").union(.whitespaces))
        if rest.isEmpty || rest.allSatisfy(\.isNumber) { return nil }
        return rest
    }
}

/// "Waiting for you" at the bottom of the sidebar: one row with a count, like Decisions and the
/// inbox; the sessions (with their permission buttons) open in a popover beside the sidebar, so
/// the list above never loses room to them.
struct WaitingTray: View {
    let sessions: [DeckSession]
    let maxHeight: CGFloat
    @State private var showList = false
    @State private var contentHeight: CGFloat = 0
    @Environment(AppModel.self) private var model

    var body: some View {
        let blocked = sessions.contains { model.status(of: $0.id).display.isBlocked }
        VStack(spacing: 0) {
            Divider()
            Button { showList.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bell.badge.fill")
                        .foregroundStyle(blocked ? StatusStyle.blocked : StatusStyle.idle)
                    Text("Waiting for You").sidebarFont(.callout, weight: .semibold)
                    Spacer()
                    Text("\(sessions.count)").sidebarFont(.caption, weight: .bold).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(blocked ? StatusStyle.blocked : StatusStyle.idle, in: Capsule())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .sidebarRowPadding(7)
            .help("Sessions waiting for you; next one: ⌘J")
            .popover(isPresented: $showList, arrowEdge: .trailing) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(sessions) { session in
                            WaitingRow(session: session) { showList = false }
                        }
                    }
                    .padding(8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: 340, height: min(max(contentHeight, 1), 560))
                .environment(model)
            }
            .onChange(of: sessions.isEmpty) { _, empty in if empty { showList = false } }
        }
        .background(.bar)
    }
}

/// A session that needs the user, with its project and what it is waiting for.
struct WaitingRow: View {
    @Environment(AppModel.self) private var model
    let session: DeckSession
    /// Called after a click opened the session (the popover closes); not for its buttons.
    var onOpen: (() -> Void)? = nil

    var body: some View {
        let status = model.status(of: session.id)
        let project = model.deck.project(session.projectID)?.name ?? ""
        HStack(alignment: .top, spacing: 8) {
            StatusDot(display: status.display, unseen: model.isUnseenIdle(session.id))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(session.name).fontWeight(.semibold).lineLimit(1)
                    if !session.name.hasPrefix(project) {
                        Text(project).sidebarFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                StatusPill(display: status.display, unseen: true)
                if let detail = status.detail {
                    Text(detail)
                        .sidebarFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                PermissionButtons(sessionID: session.id).padding(.top, 2)
            }
            Spacer(minLength: 4)
            RowTime(date: status.updatedAt)
        }
        .sidebarRowPadding(5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(status.display.isBlocked ? StatusStyle.blocked.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .flashOnStateChange(status.display)
        .contentShape(Rectangle())
        .onTapGesture {
            model.revealInSidebar(session.id)
            onOpen?()
        }
        .contextMenu { SessionMenu(session: session) }
        .onDrag {
            model.draggedSessionID = session.id
            model.lastDraggedSessionID = session.id
            return NSItemProvider(object: session.id.uuidString as NSString)
        }
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: DeckSession

    var body: some View {
        let status = model.status(of: session.id)
        let unseen = model.isUnseenIdle(session.id)
        HStack(spacing: 8) {
            StatusDot(display: status.display, unseen: unseen)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if session.kind == .shell {
                        Image(systemName: session.terminalAgent?.systemImage ?? "apple.terminal").sidebarFont(.caption).foregroundStyle(.secondary)
                            .help(session.terminalAgent?.displayName ?? "")
                    }
                    Text(session.name).lineLimit(1)
                    if let worktree = session.worktreeName {
                        Label(worktree, systemImage: "arrow.triangle.branch")
                            .labelStyle(.titleAndIcon)
                            .sidebarFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help("Separate git worktree: \(session.workingDirectory ?? worktree)")
                    }
                    GitHubLinkBadge(session: session)
                    RemoteControlBadge(sessionID: session.id)
                    Spacer(minLength: 4)
                    RowTime(date: status.updatedAt)
                }
                SessionStatusLine(session: session, status: status, unseen: unseen)
            }
        }
        .sidebarRowPadding(3)
        .flashOnStateChange(status.display)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedSessionID = session.id }
        .contextMenu { SessionMenu(session: session) }
        .onDrag {
            model.draggedSessionID = session.id
            model.lastDraggedSessionID = session.id
            return NSItemProvider(object: session.id.uuidString as NSString)
        }
        .id(session.id)
    }
}

/// Status pill, shell badge and detail under a session's name. A seen "your turn" gets no pill
/// (its hollow dot says enough), so only what needs the user stands out.
struct SessionStatusLine: View {
    let session: DeckSession
    let status: SessionStatus
    let unseen: Bool

    var body: some View {
        // A failed command keeps its pill once seen.
        let quiet = status.display.isIdle && !unseen && status.display.program?.state != .failed
        let detail = status.detail ?? session.startupCommand.map { "▶︎ " + $0 }
        let hasBadge = session.kind == .shell && session.startupCommand != nil
        if !quiet || hasBadge || detail != nil {
            HStack(spacing: 6) {
                if !quiet { StatusPill(display: status.display, unseen: unseen) }
                ShellStartBadge(session: session)
                if let detail {
                    Text(detail)
                        .sidebarFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(detail)
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: status.detail)
            .clipped()
        }
    }
}

/// "3m" next to a row, refreshed every 15 seconds.
struct RowTime: View {
    let date: Date?

    var body: some View {
        if let date {
            VisibleTimeline(every: 15) { now in
                Text(RelativeTime.short(date, now: now))
                    .sidebarFont(.caption2, monospacedDigit: true)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Right-click menu for a session — same in the sidebar, the waiting list and the menu bar.
struct SessionMenu: View {
    @Environment(AppModel.self) private var model
    let session: DeckSession

    var body: some View {
        if let stamp = model.pendingPermissionStamp(session.id) {
            Button("Allow") { model.approvePermission(session.id, expectedAt: stamp) }
            Button("Deny") { model.denyPermission(session.id, expectedAt: stamp) }
            Divider()
        }
        if !model.deck.visiblePanes.contains(session.id) {
            Button("Open Beside") { model.openBeside(session.id) }
        } else if model.deck.panes.count > 1 {
            Button("Close Pane") { model.closePane(session.id) }
        }
        Divider()
        if session.kind == .claude, model.terminals.isRunning(session.id) {
            Button("Queue a Message…") { QueueStrip.askToQueue(session.id, model: model) }
            AskAgentMenu(sessionID: session.id)
        }
        if model.terminals.isRunning(session.id) {
            Button(session.kind == .shell ? String(localized: "Restart Terminal") : String(localized: "Restart Session")) {
                Task { await model.restartSession(session.id) }
            }
            .disabled(!model.canRestart(session.id))
            Button(session.kind == .shell ? String(localized: "Close Terminal") : String(localized: "End Session")) { model.stop(session.id) }
            SessionAccountMenu(session: session)
            if model.remoteControlOn.contains(session.id) {
                Button("Turn Off Remote Control") { model.turnOffRemoteControl([session.id], by: "Owner") }
                    .disabled(model.remoteControlOffPending.contains(session.id))
            }
        } else if session.kind == .shell {
            Button("Reopen") { model.launch(session.id, resume: false); model.selectedSessionID = session.id }
        } else {
            Button("Resume") { model.launch(session.id, resume: true); model.selectedSessionID = session.id }
            Button("Start Fresh") { model.launch(session.id, resume: false); model.selectedSessionID = session.id }
            SessionAccountMenu(session: session)
            Toggle("Mirror Replies to Owner Inbox", isOn: Binding(
                get: { model.inbox.mirrored.contains(session.id) },
                set: { model.setInboxMirror(session.id, $0) }
            ))
        }
        if session.kind == .shell {
            Divider()
            Button(session.startupCommand == nil ? String(localized: "Startup Command…") : String(localized: "Startup Command: \(session.startupCommand!)…")) {
                if let command = TextPrompt.ask(
                    title: String(localized: "Command to run when the terminal opens"),
                    placeholder: String(localized: "yarn start (leave empty for none)"),
                    initial: session.startupCommand ?? "",
                    allowEmpty: true
                ) {
                    model.mutate {
                        $0.updateSession(session.id) {
                            $0.startupCommand = command.isEmpty ? nil : command
                            if command.isEmpty { $0.autoStart = false } else if session.startupCommand == nil { $0.autoStart = true }
                        }
                    }
                }
            }
            if session.startupCommand != nil {
                Toggle("Start Automatically When the App Opens", isOn: Binding(
                    get: { session.autoStart },
                    set: { value in model.mutate { $0.updateSession(session.id) { $0.autoStart = value } } }
                ))
            }
            // An agent terminal the owner opened: his agents of this project may type into it
            // (`claudedeck send`) unless he turns it off here. Only this menu sets it.
            if session.terminalAgent != nil, session.openedBy == nil {
                Toggle("Agents of This Project May Type Here", isOn: Binding(
                    get: { model.deck.session(session.id)?.openToProjectAgents ?? false },
                    set: { value in model.mutate { $0.updateSession(session.id) { $0.agentsMayType = value ? nil : false } } }
                ))
            }
            // On or off for this terminal; back to the default in Settings when it matches it.
            Toggle("Show Program Status", isOn: Binding(
                get: { model.deck.showsProgramStatus(session.id) },
                set: { value in model.setShowProgramStatus(value == model.deck.settings.terminalProgramStatus ? nil : value, for: session.id) }
            ))
            if model.deck.showsProgramStatus(session.id) {
                // A dev server or watcher shows as a server, not as working (TerminalService.swift).
                Picker("Server", selection: Binding(
                    get: { model.deck.session(session.id)?.serviceOverride },
                    set: { model.setServiceOverride($0, for: session.id) }
                )) {
                    Text("Automatic (Listens on a Port)").tag(Bool?.none)
                    Text("Mark as Server").tag(Bool?.some(true))
                    Text("Not a Server").tag(Bool?.some(false))
                }
            }
        }
        Divider()
        GitHubLinkMenuItems(session: session)
        Divider()
        Button("Rename…") {
            if let name = TextPrompt.ask(title: String(localized: "Rename Session"), placeholder: String(localized: "Name"), initial: session.name) {
                model.renameSession(session.id, to: name)
            }
        }
        Divider()
        Button("End and Remove…", role: .destructive) {
            if Confirm.ask(String(localized: "End \"\(session.name)\" and remove it from the list?"),
                           detail: String(localized: "The running process is stopped. The Claude conversation history is kept and can be reopened from the project's \"Resume Previous Conversation…\" menu."),
                           action: String(localized: "End and Remove")) {
                model.removeSession(session.id)
            }
        }
    }
}

struct ProjectMenu: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Binding var showResume: Bool

    var body: some View {
        NewSessionItems(project: project, showResume: $showResume)
        let projectSessions = model.deck.sessions(in: project.id)
        if projectSessions.count > 1 {
            Button("Open Sessions Side by Side") {
                for s in projectSessions.prefix(DeckData.maxPanes) where !model.deck.visiblePanes.contains(s.id) {
                    model.openBeside(s.id, anchor: model.deck.panes.last)
                }
            }
        }
        let running = projectSessions.filter { model.terminals.isRunning($0.id) }
        if !running.isEmpty {
            Button("End All Sessions (\(running.count))") { running.forEach { model.stop($0.id) } }
        }
        Divider()
        Button(project.pinned ? String(localized: "Unpin") : String(localized: "Pin")) {
            model.mutate { $0.updateProject(project.id) { $0.pinned.toggle() } }
        }
        ProjectAccountMenu(project: project)
        ProjectStatusMenuItems(project: project)
        CoordinatorToggle(project: project)
        SharedAgentToggle(project: project)
        Menu("Move to Group") {
            ForEach(model.deck.groups) { group in
                Button(group.name) { model.mutate { $0.updateProject(project.id) { $0.groupID = group.id } } }
            }
            if project.groupID != nil {
                Button("Remove from Group") { model.mutate { $0.updateProject(project.id) { $0.groupID = nil } } }
            }
            Divider()
            Button("New Group…") {
                if let name = TextPrompt.ask(title: String(localized: "New Group"), placeholder: String(localized: "Group name")) {
                    model.mutate {
                        let g = $0.addGroup(name: name)
                        $0.updateProject(project.id) { $0.groupID = g.id }
                    }
                }
            }
        }
        Button("Rename…") {
            let folder = (project.path as NSString).lastPathComponent
            if let (name, renameFolder) = TextPrompt.ask(title: String(localized: "Rename Project"), placeholder: String(localized: "Name"),
                                                         initial: project.name,
                                                         option: String(localized: "Rename the folder too (“\(folder)”)")),
               let problem = model.renameProject(project.id, to: name, folder: renameFolder) {
                let alert = NSAlert()
                alert.messageText = String(localized: "The folder wasn't renamed")
                alert.informativeText = problem
                alert.runAsSheet()
            }
        }
        if AgendaController.shared.board(project.id) != nil {
            Button("Agenda Board") { model.showAgenda(project.id) }
        }
        Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(project.path, forType: .string)
        }
        if VSCode.isInstalled {
            Button("Open in VS Code") { VSCode.open(URL(fileURLWithPath: project.path)) }
        }
        Divider()
        Button("Remove Project…", role: .destructive) {
            let count = model.deck.sessions(in: project.id).count
            if Confirm.ask(String(localized: "Remove \"\(project.name)\" from the list?"),
                           detail: (count > 0 ? String(localized: "Its \(count) sessions are ended and removed. ") : "") + String(localized: "The folder and its files are not touched."),
                           action: String(localized: "Remove")) {
                model.removeProject(project.id)
            }
        }
    }
}

struct GroupMenu: View {
    @Environment(AppModel.self) private var model
    let group: ProjectGroup
    @Binding var pickingProjects: Bool

    var body: some View {
        Button("Choose Projects…") { pickingProjects = true }
        Divider()
        Button("Rename…") {
            if let name = TextPrompt.ask(title: String(localized: "Rename Group"), placeholder: String(localized: "Name"), initial: group.name) {
                model.mutate { $0.updateGroup(group.id) { $0.name = name } }
            }
        }
        Menu("Color") {
            ForEach(0..<GroupPalette.count, id: \.self) { i in
                Button(GroupPalette.names[i]) { model.mutate { $0.updateGroup(group.id) { $0.colorIndex = i } } }
            }
        }
        Divider()
        Button("Delete Group…", role: .destructive) {
            if Confirm.ask(String(localized: "Delete the group \"\(group.name)\"?"), detail: String(localized: "Its projects are not deleted; they just leave the group."), action: String(localized: "Delete Group")) {
                model.mutate { $0.removeGroup(group.id) }
            }
        }
    }
}

/// Small modal text prompt (context menus can't host SwiftUI alerts reliably).
enum TextPrompt {
    @MainActor
    /// Returns nil on cancel; "" only when `allowEmpty` (e.g. clearing a value).
    static func ask(title: String, placeholder: String, initial: String = "", allowEmpty: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runAsSheet() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty && !allowEmpty ? nil : value
    }

    /// The same with a checkbox under the field (off at first); nil on cancel.
    @MainActor
    static func ask(title: String, placeholder: String, initial: String = "", option: String) -> (String, Bool)? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        let checkbox = NSButton(checkboxWithTitle: option, target: nil, action: nil)
        let stack = NSStackView(views: [field, checkbox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: 56)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runAsSheet() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : (value, checkbox.state == .on)
    }
}

/// Checklist to assign many projects to a group at once.
struct GroupProjectsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let group: ProjectGroup
    @State private var chosen: Set<UUID> = []
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(group.name) — Projects").font(.headline)
            TextField("Search", text: $filter).textFieldStyle(.roundedBorder)
            List {
                ForEach(visibleProjects) { project in
                    Toggle(isOn: Binding(
                        get: { chosen.contains(project.id) },
                        set: { on in if on { chosen.insert(project.id) } else { chosen.remove(project.id) } }
                    )) {
                        HStack {
                            Text(project.name)
                            if let other = project.groupID, other != group.id, let name = model.deck.groups.first(where: { $0.id == other })?.name {
                                Text(name).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(project.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                        }
                    }
                }
            }
            .frame(minHeight: 280)
            HStack {
                Button("Select All") { chosen.formUnion(visibleProjects.map(\.id)) }
                Button("None") { chosen.subtract(visibleProjects.map(\.id)) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 460)
        .onAppear { chosen = Set(model.deck.projects.filter { $0.groupID == group.id }.map(\.id)) }
    }

    private var visibleProjects: [Project] {
        let all = model.deck.projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !filter.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) || $0.path.localizedCaseInsensitiveContains(filter) }
    }

    private func save() {
        model.mutate { deck in
            for project in deck.projects {
                if chosen.contains(project.id) {
                    deck.updateProject(project.id) { $0.groupID = group.id }
                } else if project.groupID == group.id {
                    deck.updateProject(project.id) { $0.groupID = nil }
                }
            }
        }
        dismiss()
    }
}

/// "Are you sure?" confirmation for destructive actions.
enum Confirm {
    @MainActor
    static func ask(_ title: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runAsSheet() == .alertFirstButtonReturn
    }
}


/// Everything that can be started in a project — shared by the project's "+" menu and its
/// right-click menu so both offer the same choices.
struct NewSessionItems: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @Binding var showResume: Bool

    var body: some View {
        Button {
            model.newSession(in: project.id)
        } label: {
            Label("New Claude Session", systemImage: "sparkles")
        }
        Button {
            model.promptWorktreeSession(in: project)
        } label: {
            Label("New Claude Session (Separate Worktree)…", systemImage: "arrow.triangle.branch")
        }
        .disabled(!model.isGitRepository(project))
        NewSessionOnAccountMenu(project: project)
        Button {
            showResume = true
        } label: {
            Label("Resume Previous Conversation…", systemImage: "clock.arrow.circlepath")
        }
        Divider()
        Button {
            model.newShell(in: project.id)
        } label: {
            Label("New Terminal", systemImage: "apple.terminal")
        }
        if model.deck.settings.antigravityEnabled {
            Button {
                model.newAgentSession(in: project.id, agent: .antigravity)
            } label: {
                Label("New Antigravity Session", systemImage: TerminalAgent.antigravity.systemImage)
            }
            .disabled(!model.agentAvailable(.antigravity))
        }
        if model.deck.settings.codexEnabled {
            Button {
                model.newAgentSession(in: project.id, agent: .codex)
            } label: {
                Label("New Codex Session", systemImage: TerminalAgent.codex.systemImage)
            }
            .disabled(!model.agentAvailable(.codex))
        }
        Button {
            if let command = TextPrompt.ask(title: String(localized: "Command to run on open"), placeholder: "yarn start") {
                model.newCommandShell(in: project.id, command: command)
            }
        } label: {
            Label("New Terminal with Command…", systemImage: "bolt")
        }
    }
}


/// The Simulators tab one click away, like Decisions and Agents (also File › Simulators…).
struct SimulatorsTray: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button { model.showSimulators() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "iphone").foregroundStyle(booted.isEmpty ? Color.secondary : Color.green)
                    Text("Simulators").sidebarFont(.callout, weight: .semibold)
                    Spacer()
                    // "3 running · 7.2 GB" as plain text: booted ones (shut-down ones don't count) and their memory together; nothing when none are open.
                    if !booted.isEmpty {
                        Text(summary).sidebarFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .sidebarRowPadding(7)
            .help("Simulators (File › Simulators…)")
        }
        .background(.bar)
        // The list and memory every 30 s while the row shows; the list again when the load
        // sampler counts a different number of booted simulators.
        .task {
            let sims = SimulatorsController.shared
            while !Task.isCancelled {
                if let counted = model.systemLoad.latest?.simulators, counted != sims.booted.count { await sims.reloadList() }
                await sims.sampleForRemote(model: model, every: .seconds(30))
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var booted: [Simulator] { SimulatorsController.shared.booted }

    private var summary: String {
        let total = SimulatorsController.shared.totalMemory
        let count = String(localized: "\(booted.count) running")
        guard total > 0 else { return count }
        return count + " · " + ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .memory)
    }
}


/// The sidebar while its search field has text: matching sessions (running first, then recent)
/// and projects whose name matches. A click opens it and clears the search.
struct SidebarSearchResults: View {
    @Environment(AppModel.self) private var model
    let query: String
    let done: () -> Void

    var body: some View {
        let results = model.sidebarSearchResults(query)
        List {
            if results.isEmpty {
                Text("No session or project matches").font(.callout).foregroundStyle(.tertiary)
            }
            ForEach(results, id: \.self) { id in
                Group {
                    if let session = model.deck.session(id) {
                        resultRow(session)
                    } else if let project = model.deck.project(id) {
                        Label(project.name, systemImage: "folder").lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    model.openSidebarSearchResult(id)
                    done()
                }
            }
        }
        .listStyle(.sidebar)
        // A sidebar list is see-through (vibrancy): without its own background the session
        // list under this overlay shows through and the results look buried behind it.
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func resultRow(_ session: DeckSession) -> some View {
        let status = model.status(of: session.id)
        let project = model.deck.project(session.projectID)?.name ?? ""
        return HStack(spacing: 8) {
            StatusDot(display: status.display, unseen: model.isUnseenIdle(session.id))
            if session.kind == .shell {
                Image(systemName: session.terminalAgent?.systemImage ?? "apple.terminal").sidebarFont(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name).lineLimit(1)
                if !session.name.hasPrefix(project) {
                    Text(project).sidebarFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            RowTime(date: status.updatedAt)
        }
        .contextMenu { SessionMenu(session: session) }
    }
}
