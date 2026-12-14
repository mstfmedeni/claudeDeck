import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct AntigravityUsageTests {
    @Test func parsesTheRealAnswer() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/agy-usage.json")
        let usage = try #require(AntigravityUsage.parse(try Data(contentsOf: url)))
        #expect(usage.groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])
        let gemini = usage.groups[0]
        #expect(gemini.buckets.map(\.window) == ["weekly", "5h"])
        #expect(gemini.buckets[0].usedPercent == 0)
        #expect(gemini.buckets[1].resetsAt == ISO8601DateFormatter().date(from: "2026-12-15T03:20:07Z"))
        #expect(usage.groups[1].buckets[0].resetsAt == nil)
    }

    @Test func tightestAndPercent() {
        let group = AntigravityUsage.Group(name: "G", buckets: [
            .init(id: "w", window: "weekly", remaining: 0.7, resetsAt: nil),
            .init(id: "5", window: "5h", remaining: 0.25, resetsAt: nil),
            .init(id: "x", window: "5h", remaining: nil, resetsAt: nil),
        ])
        #expect(group.tightest?.id == "5")
        #expect(group.tightest?.usedPercent == 75)
    }

    @Test func signedOutOrGarbageIsNil() {
        #expect(AntigravityUsage.parse(Data("Error: Please sign in".utf8)) == nil)
        #expect(AntigravityUsage.parse(Data(#"{"status":"ERROR"}"#.utf8)) == nil)
    }

    @Test func accountListLine() {
        let usage = AntigravityUsage(groups: [
            .init(name: "Gemini Models", buckets: [.init(id: "w", window: "weekly", remaining: 0.7, resetsAt: nil),
                                                   .init(id: "5", window: "5h", remaining: 0.88, resetsAt: nil)]),
            .init(name: "Claude and GPT models", buckets: [.init(id: "x", window: "5h", remaining: nil, resetsAt: nil)]),
        ], fetchedAt: Date())
        #expect(usage.listLine() == "Antigravity (agy): Gemini weekly 30% · 5h 12%; Claude/GPT ?")
    }

    @Test func terminalAgentsOnTheWire() throws {
        let project = UUID()
        guard case .startAgent(let id, let agent, let prompt)? = try RemoteMessage.decode(
            RemoteMessage.startAgent(projectID: project, agent: RemoteTerminalAgent.antigravity, prompt: "hi").frame()) else {
            Issue.record("startAgent didn't round-trip"); return
        }
        #expect(id == project && agent == "antigravity" && prompt == "hi")

        var session = RemoteSession(id: UUID(), name: "p · Antigravity", project: "p", state: .shell)
        session.kind = RemoteSession.terminalKind
        session.terminalAgent = RemoteTerminalAgent.antigravity
        var snapshot = RemoteSnapshot(hostName: "Mac", sessions: [session])
        snapshot.features = RemoteSnapshot.Feature.all
        snapshot.terminalAgents = [RemoteTerminalAgent(id: "antigravity", name: "Antigravity",
                                                       quotas: [.init(name: "Gemini", fiveHour: 12, week: 30)])]
        guard case .snapshot(let back)? = try RemoteMessage.decode(RemoteMessage.snapshot(snapshot).frame()) else {
            Issue.record("snapshot didn't round-trip"); return
        }
        #expect(back.supports(RemoteSnapshot.Feature.terminalAgents))
        #expect(back.sessions[0].terminalAgent == "antigravity" && back.sessions[0].isTerminal)
        #expect(back.terminalAgents == snapshot.terminalAgents)
    }
}
