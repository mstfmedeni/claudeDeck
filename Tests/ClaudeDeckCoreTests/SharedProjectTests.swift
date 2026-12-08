import Foundation
import Testing
@testable import ClaudeDeckCore

/// Shared (standing agent) projects (`Project.shared`, SessionCLIShared.swift): the flag's
/// storage, `send` and `resume` for any caller, owner stops, and `project set`'s permission.
@Suite struct SharedProjectTests {
    // MARK: The flag

    @Test func storedOnlyWhenOn() throws {
        var project = Project(path: "/tmp/DesignGate")
        #expect(!project.isShared && project.shared == nil)
        project.isShared = true
        #expect(project.shared == true)
        let data = try JSONEncoder().encode(project)
        #expect(String(decoding: data, as: UTF8.self).contains(#""shared":true"#))
        #expect(try JSONDecoder().decode(Project.self, from: data).isShared)
        project.isShared = false
        #expect(project.shared == nil)
        #expect(!String(decoding: try JSONEncoder().encode(project), as: UTF8.self).contains("shared"))
        // Older decks have no key.
        let old = #"{"id":"\#(UUID().uuidString)","path":"/tmp/x","name":"x","pinned":false,"collapsed":false}"#
        #expect(try !JSONDecoder().decode(Project.self, from: Data(old.utf8)).isShared)
    }

    // MARK: send

    @Test func sendTypesIntoASharedClaudeSession() {
        let me = UUID(), gate = UUID()
        func delivery(kind: SessionKind = .claude, shared: Bool, mayType: Bool = false) -> SessionCLI.Delivery {
            SessionCLI.delivery(caller: me, target: gate, targetKind: kind, targetOpenedBy: nil, besideCaller: false,
                                mayTypeIntoClaude: mayType, targetShared: shared)
        }
        #expect(delivery(shared: false) == .note)
        #expect(delivery(shared: true) == .type)
        #expect(delivery(shared: false, mayType: true) == .type)
        // A plain terminal of a shared project is still not anyone's.
        #expect(delivery(kind: .shell, shared: true) == .refuse("not_yours"))
        // Never itself.
        #expect(SessionCLI.delivery(caller: me, target: me, targetKind: .claude, targetOpenedBy: nil, besideCaller: false,
                                    mayTypeIntoClaude: false, targetShared: true) == .refuse("cannot_send_to_self"))
    }

    @Test func sendFromASharedSessionResumesTheRequester() {
        // A gate and a lead of another project, both started by the same coordinator.
        let gate = UUID(), lead = UUID(), coordinator = UUID()
        let startedBy = [gate: coordinator, lead: coordinator]
        func may(shared: Bool = true, setting: Bool = true, type: Bool = true, listed: Bool = true, openedBy: UUID? = nil,
                 target: UUID? = nil) -> Bool {
            SessionCLI.sendMayResume(caller: gate, callerOpenedBy: openedBy, target: target ?? lead, startedBy: startedBy,
                                     startSetting: setting, mayTypeIntoClaude: type, callerShared: shared, targetListed: listed)
        }
        #expect(may())
        #expect(!may(shared: false) && !may(setting: false) && !may(type: false) && !may(listed: false))
        #expect(!may(openedBy: UUID()) && !may(target: gate))
        // `resume` and `close` are unchanged.
        #expect(SessionCLI.mayResume(caller: gate, target: lead, targetKind: .claude, running: false, resumable: true,
                                     startedBy: startedBy, settingOn: true) == .notYours)
        #expect(!SessionCLI.mayClose(caller: gate, target: lead, startedBy: startedBy))
    }

    @Test func sendResumesASharedSessionForAnyCaller() {
        let me = UUID(), gate = UUID(), gateLead = UUID()
        let startedBy = [gate: gateLead]
        func may(shared: Bool, setting: Bool = true, openedBy: UUID? = nil, target: UUID? = nil) -> Bool {
            SessionCLI.sendMayResume(caller: me, callerOpenedBy: openedBy, target: target ?? gate, startedBy: startedBy,
                                     startSetting: setting, targetShared: shared)
        }
        #expect(!may(shared: false))
        #expect(may(shared: true))
        // The other guards stay: the setting, the `start` scope (a terminal a session opened), itself.
        #expect(!may(shared: true, setting: false))
        #expect(!may(shared: true, openedBy: UUID()))
        #expect(!may(shared: true, target: me))
        // The automatic resume still leaves owner-stopped sessions alone.
        #expect(SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: .owner, resumable: true) == .notAgentClosed)
        #expect(SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: .agent, resumable: true) == .resume)
        // Ended by itself (crash, /exit): only a shared project's session resumes; the owner's Stop never.
        #expect(SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: .exited, resumable: true) == .notAgentClosed)
        #expect(SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: .exited, resumable: true, shared: true) == .resume)
        #expect(SessionCLI.autoResume(enabled: true, kind: .claude, running: false, stoppedBy: .owner, resumable: true, shared: true) == .notAgentClosed)
    }

    // MARK: resume

    @Test func resumeASharedSessionUnlessTheOwnerStoppedIt() {
        let me = UUID(), child = UUID(), gate = UUID(), gateLead = UUID()
        let startedBy = [child: me, gate: gateLead]
        func check(_ target: UUID, shared: Bool, stoppedBy: SessionStopper?, kind: SessionKind = .claude, running: Bool = false,
                   resumable: Bool = true, setting: Bool = true) -> SessionCLI.ResumeCheck {
            SessionCLI.mayResume(caller: me, target: target, targetKind: kind, running: running, resumable: resumable,
                                 startedBy: startedBy, settingOn: setting, targetShared: shared, stoppedBy: stoppedBy)
        }
        #expect(check(gate, shared: false, stoppedBy: .agent) == .notYours)
        #expect(check(gate, shared: true, stoppedBy: .agent) == .allowed)
        #expect(check(gate, shared: true, stoppedBy: nil) == .allowed)
        #expect(check(gate, shared: true, stoppedBy: .owner) == .ownerStopped)
        // Its own chain resumes it whoever stopped it, shared or not (unchanged).
        #expect(check(child, shared: false, stoppedBy: .owner) == .allowed)
        #expect(check(child, shared: true, stoppedBy: .owner) == .allowed)
        // The other checks as before.
        #expect(check(gate, shared: true, stoppedBy: .agent, setting: false) == .settingOff)
        #expect(check(gate, shared: true, stoppedBy: .agent, running: true) == .running)
        #expect(check(gate, shared: true, stoppedBy: .agent, resumable: false) == .notResumable)
        #expect(check(gate, shared: true, stoppedBy: .agent, kind: .shell) == .notClaude)
        #expect(check(me, shared: true, stoppedBy: .agent) == .running)
    }

    @Test func ownerStoppedIsAClearRefusal() throws {
        let response = try #require(SessionCLI.ResumeCheck.ownerStopped.response)
        #expect(response.status == 403)
        #expect(SessionCLI.errorCode(of: response) == "owner_stopped")
        #expect(response.headers[SessionCLI.exitHeader] == String(SessionCLI.Exit.refused.rawValue))
        #expect(String(decoding: response.body, as: UTF8.self).contains("only the owner resumes it"))
    }

    // MARK: project set

    @Test func routeAndScope() {
        #expect(SessionCLI.match(method: "POST", path: "/v1/cli/projects/DesignGate/shared") == .route(.setProjectShared("DesignGate")))
        #expect(SessionCLI.match(method: "POST", path: "/v1/cli/projects/%2FUsers%2Fme%2FGate/shared") == .route(.setProjectShared("/Users/me/Gate")))
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/projects/x/shared") == .methodNotAllowed)
        #expect(SessionCLI.Route.setProjectShared("x").scope == .projectStatus)
        #expect(!SessionCLI.openedScopes.contains(.projectStatus))
    }

    @Test func whoMaySetIt() {
        let own = Project(path: "/tmp/lead")
        var coordinator = Project(path: "/tmp/coord")
        coordinator.isCoordinator = true
        let other = UUID()
        #expect(SessionCLI.maySetShared(callerProject: own, target: own.id))
        #expect(!SessionCLI.maySetShared(callerProject: own, target: other))
        #expect(SessionCLI.maySetShared(callerProject: coordinator, target: other))
        #expect(!SessionCLI.maySetShared(callerProject: nil, target: other))
        let refusal = SessionCLI.notCoordinatorForShared
        #expect(refusal.status == 403 && SessionCLI.errorCode(of: refusal) == "not_coordinator")
    }

    @Test func formAndAnswer() throws {
        #expect(SessionCLI.sharedValue(["shared": "1"]) == true)
        #expect(SessionCLI.sharedValue(["shared": "0"]) == false)
        #expect(SessionCLI.sharedValue(["shared": "yes"]) == nil)
        #expect(SessionCLI.sharedValue([:]) == nil)
        let on = SessionCLIProjectShared(project: "DesignGate", shared: true)
        #expect(on.text == "DesignGate: shared (any session may message and resume it)")
        let json = String(decoding: try JSONEncoder().encode(on), as: UTF8.self)
        #expect(json.contains(#""project":"DesignGate""#) && json.contains(#""shared":true"#))
        #expect(SessionCLIProjectShared(project: "x", shared: false).text == "x: not shared")
    }

    @Test func projectsListMarksShared() throws {
        let shared = SessionCLIProject(id: UUID(), name: "DesignGate", path: "/a", group: nil, sessions: 1, shared: true)
        let plain = SessionCLIProject(id: UUID(), name: "App", path: "/b", group: nil, sessions: 2)
        let text = SessionCLI.projectsText([shared, plain])
        #expect(text.contains("DesignGate (shared)") && !text.contains("App (shared)"))
        #expect(String(decoding: try JSONEncoder().encode(shared), as: UTF8.self).contains(#""shared":true"#))
    }
}
