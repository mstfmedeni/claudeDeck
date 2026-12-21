import Foundation
import Testing
@testable import ClaudeDeckCore

/// `session.prompt_done`: the result of a prompt an agent typed goes back to it once.
struct AgentPromptDoneTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func wait(working: Bool = false) -> AgentPromptWait {
        AgentPromptWait(agentID: UUID(), agentName: "grok bot - kodcu", since: start, sawWorking: working)
    }

    @Test func headerNamesTheAgent() {
        #expect(AgentPromptDone.prefixed("Fix it", agent: "kod checker")
                == "[kod checker'dan, ClaudeDeck üzerinden · sonuç ona otomatik dönecek]\nFix it")
    }

    @Test func turnEndsAfterWorking() {
        let soon = start.addingTimeInterval(5)
        #expect(AgentPromptDone.step(wait(), state: "idle", running: true, now: soon) == .wait)
        #expect(AgentPromptDone.step(wait(), state: "running", running: true, now: soon) == .markWorking)
        #expect(AgentPromptDone.step(wait(working: true), state: "running", running: true, now: soon) == .wait)
        #expect(AgentPromptDone.step(wait(working: true), state: "idle", running: true, now: soon) == .send(.completed))
        // Never seen working (a very quick turn): done once it settled.
        #expect(AgentPromptDone.step(wait(), state: "idle", running: true, now: start.addingTimeInterval(120)) == .send(.completed))
    }

    @Test func waitingForTheOwnerAndStopsAreSentAtOnce() {
        let soon = start.addingTimeInterval(5)
        #expect(AgentPromptDone.step(wait(), state: "needsPermission", running: true, now: soon) == .send(.waitingPermission))
        #expect(AgentPromptDone.step(wait(), state: "needsAnswer", running: true, now: soon) == .send(.waitingQuestion))
        #expect(AgentPromptDone.step(wait(working: true), state: "stopped", running: false, now: soon) == .send(.error))
        #expect(AgentPromptDone.step(wait(), state: "starting", running: false, now: soon) == .wait)
        #expect(AgentPromptDone.step(wait(), state: "running", running: true, now: start.addingTimeInterval(7 * 3600)) == .drop)
    }

    @Test func payloadFitsAndMasksSecrets() throws {
        let long = String(repeating: "çok uzun \"cevap\" satırı\n", count: 400) + " sk-ant-abcdefghijklmnopqrstuvwxyz123456"
        let payload = AgentPromptDone.payload(wait: wait(), sessionID: UUID(), sessionName: "WorkoutTracker", project: "Setvia",
                                              state: .completed, lastMessage: long, diff: nil)
        let body = try AgentJSON.encode(payload)
        #expect(body.count <= AgentPromptDone.maxBytes)
        #expect(payload.truncated && !payload.lastMessage.isEmpty)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["event"] as? String == "session.prompt_done")
        #expect(json["state"] as? String == "completed")
        #expect(json["request_id"] as? String != nil && json["session_id"] as? String != nil)
        let short = AgentPromptDone.payload(wait: wait(), sessionID: UUID(), sessionName: "S", project: "P", state: .error,
                                            lastMessage: "key sk-ant-abcdefghijklmnopqrstuvwxyz123456 done", diff: nil)
        #expect(!short.truncated && short.lastMessage.contains("[redacted]") && !short.lastMessage.contains("sk-ant"))
    }

    @Test func diffSummaryCountsFilesAndLines() {
        let diff = """
        diff --git a/A.swift b/A.swift
        --- a/A.swift
        +++ b/A.swift
        @@ -1,2 +1,2 @@
        -old
        +new
        +more
        diff --git a/B.md b/B.md
        --- a/B.md
        +++ b/B.md
        -gone
        """
        #expect(AgentPromptDone.diffSummary(diff) == "2 files, +2 −2: A.swift, B.md")
        #expect(AgentPromptDone.diffSummary(nil) == "")
    }
}
