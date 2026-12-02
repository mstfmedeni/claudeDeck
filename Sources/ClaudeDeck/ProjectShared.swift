import ClaudeDeckCore
import SwiftUI

/// A shared (standing agent) project (`Project.shared`, SessionCLIShared.swift): any session may
/// message its Claude sessions and resume the ones a session stopped. The owner turns it on from
/// the project's context menu; sessions with `claudedeck project set PROJECT --shared` (their own
/// project, or any from a coordinator project). Contract: docs/agents.md.
extension AppModel {
    func setShared(_ id: UUID, _ on: Bool) {
        guard let project = deck.project(id), project.isShared != on else { return }
        mutate { $0.updateProject(id) { $0.isShared = on } }
        logAgent("ClaudeDeck", inbound: false, "\(project.name) is " + (on ? "now a shared agent project" : "no longer a shared agent project"))
    }

    /// `POST /v1/cli/projects/{ref}/shared` (`shared=1|0`).
    func cliSetProjectShared(_ caller: UUID, ref: String, form: [String: String], json: Bool) -> AgentHTTPResponse {
        let callerSession = deck.session(caller)
        let callerName = callerSession?.name ?? "claudedeck"
        guard let on = SessionCLI.sharedValue(form) else { return SessionCLI.failure(400, "bad_request", exit: .usage) }
        let project: Project
        switch statusProject(caller, ref) {
        case .failure(let refusal): return refusal.response
        case .success(let found): project = found
        }
        let flag = on ? "--shared" : "--no-shared"
        guard SessionCLI.maySetShared(callerProject: callerSession.flatMap { deck.project($0.projectID) }, target: project.id) else {
            logAgent(callerName, inbound: true, "claudedeck project set \(flag) · \(project.name): refused (not its project)", ok: false)
            return SessionCLI.notCoordinatorForShared
        }
        if project.isShared != on {
            mutate(userInitiated: false) { $0.updateProject(project.id) { $0.isShared = on } }
            logAgent(callerName, inbound: true, "claudedeck project set \(flag) · \(project.name)")
        }
        let answer = SessionCLIProjectShared(project: project.name, shared: on)
        return SessionCLI.answer(200, answer, text: answer.text, exit: .ok, json: json)
    }
}

/// The project menu's shared switch.
struct SharedAgentToggle: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        Toggle("Shared Agent", isOn: Binding(
            get: { project.isShared },
            set: { model.setShared(project.id, $0) }
        ))
        .help("Any session may message and resume its stopped sessions")
    }
}

/// Beside a shared project's name in the sidebar.
struct SharedAgentBadge: View {
    var body: some View {
        Image(systemName: "person.2")
            .sidebarFont(.caption2)
            .foregroundStyle(.tertiary)
            .help("Shared agent")
            .accessibilityLabel("Shared agent")
    }
}
