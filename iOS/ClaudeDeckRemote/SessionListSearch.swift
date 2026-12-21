import SwiftUI

/// The session list's filter, like the Mac sidebar's: everything, only what waits for the
/// owner, or only what is working right now.
enum SessionListFilter: String, CaseIterable {
    case all, waiting, working

    func matches(_ session: RemoteSession) -> Bool {
        switch self {
        case .all: true
        case .waiting: session.needsAttention
        case .working: session.state == .running || session.state == .starting
        }
    }
}

/// All / Waiting N / Working N above the list.
struct SessionListFilterBar: View {
    @Binding var filter: SessionListFilter
    let waiting: Int
    let working: Int

    var body: some View {
        Picker("Filter", selection: $filter) {
            Text("All").tag(SessionListFilter.all)
            Text("Waiting \(waiting)").tag(SessionListFilter.waiting)
            Text("Working \(working)").tag(SessionListFilter.working)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }
}

extension SessionListView {
    /// The list while searching or filtering: the matching sessions (running first, then the
    /// most recent; closed ones can be resumed from here), then the projects whose name matches
    /// but that have no matching session (searching with the All filter only).
    @ViewBuilder
    func narrowedRows(query: String, all: [RemoteSession], running: [String: [RemoteSession]], known: [RemoteProject]) -> some View {
        let words = SidebarSearch.words(query)
        let searching = !words.isEmpty
        let candidates = all.filter { session in
            // A filter other than All is about live sessions; closed ones never wait or work.
            if filter != .all { return session.state != .notStarted && filter.matches(session) }
            return true
        }
        let ids: [UUID] = searching
            ? SidebarSearch.results(query, in: candidates.map {
                SidebarSearch.Candidate(id: $0.id, texts: [$0.name, $0.project], isOpen: $0.state != .notStarted,
                                        lastActivity: $0.updatedAt)
            })
            : candidates.map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        let sessions = ids.compactMap { byID[$0] }
        let withSessions = Set(sessions.map(\.project))
        let projects = searching && filter == .all
            ? known.filter { !withSessions.contains($0.name) && SidebarSearch.matches(words, texts: [$0.name]) }
            : []
        if sessions.isEmpty && projects.isEmpty {
            Text(emptyText(searching: searching)).listFont(.body).foregroundStyle(.secondary)
        }
        if !sessions.isEmpty {
            Section {
                ForEach(sessions) { session in
                    let siblings = running[session.project] ?? []
                    if session.state == .notStarted {
                        closedRow(session, running: siblings)
                    } else {
                        SessionRowLink(session: session, showProject: true) { AnyView(projectMenu(session.project, running: siblings)) }
                    }
                }
            } header: {
                ListHeader("Sessions")
            }
        }
        if !projects.isEmpty {
            Section {
                ForEach(projects) { project in
                    let resumable = all.filter { $0.project == project.name && $0.state == .notStarted && canStart($0) }
                    ProjectRow(name: project.name, pinned: project.pinned, count: 0, resumable: resumable, compact: true) { AnyView(newItems(project.id)) }
                        .contextMenu {
                            if !resumable.isEmpty {
                                Section("Closed sessions") { resumeButtons(resumable) }
                            }
                            projectMenu(project.name, running: [])
                        }
                }
            } header: {
                ListHeader("Projects")
            }
        }
    }

    private func emptyText(searching: Bool) -> LocalizedStringKey {
        if searching { return "No session or project matches" }
        return filter == .waiting ? "Nothing is waiting for you" : "No running sessions"
    }
}
