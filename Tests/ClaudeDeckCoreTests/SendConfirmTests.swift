import ClaudeDeckCore
import Foundation
import Testing

@Suite struct SendConfirmTests {
    private func line(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @Test func promptAsUserEntryIsRecorded() {
        let text = "[AppFactory] Shelvery: the new build is ready,\nplease check the gate file."
        let lines = line(["type": "user", "message": ["role": "user", "content": text]])
        #expect(SendConfirm.recorded(text, in: lines))
    }

    @Test func claudeCodesOwnQueueIsRecorded() {
        let text = "DesignGate → claudeDeck: Hayır, yeni bakış gerekmiyor. 76f328c farkını okudum."
        let enqueue = line(["type": "queue-operation", "operation": "enqueue", "content": text])
        let queued = line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": text]])
        #expect(SendConfirm.recorded(text, in: enqueue))
        #expect(SendConfirm.recorded(text, in: queued))
        // A dequeue or remove line alone says nothing about this text being taken now.
        let remove = line(["type": "queue-operation", "operation": "remove", "content": text])
        #expect(!SendConfirm.recorded(text, in: remove))
    }

    @Test func pasteWrapperAndLineBreaksStillMatch() {
        let text = "ReleaseGate: Pasporo 2.0.3 (8)\nUPLOAD = PASS for one TestFlight upload."
        let wrapped = "<pasted_content id=\"795b\">\nReleaseGate: Pasporo 2.0.3 (8)   UPLOAD = PASS for one TestFlight upload.\n</pasted_content>"
        #expect(SendConfirm.recorded(text, in: line(["type": "user", "message": ["content": [["type": "text", "text": wrapped]]]])))
    }

    @Test func otherTextsAndBrokenLinesAreNotRecorded() {
        let text = "AppFactory: HANDOFF'undaki açık soruya cevap"
        let lines = [
            "{not json",
            line(["type": "user", "message": ["content": "[ClaudeDeck] Your context is at 196K (over 120K)"]]),
            line(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]]),
        ].joined(separator: "\n")
        #expect(!SendConfirm.recorded(text, in: lines))
        #expect(!SendConfirm.recorded("   ", in: lines))
    }

    @Test func compactPromptHoldsUntilStale() {
        let now = Date()
        #expect(SendConfirm.hookCompacting(event: "UserPromptSubmit", state: .running, detail: "/compact", updatedAt: now, now: now))
        #expect(SendConfirm.hookCompacting(event: "UserPromptSubmit", state: .running, detail: "/compact keep the API notes", updatedAt: now, now: now))
        #expect(!SendConfirm.hookCompacting(event: "UserPromptSubmit", state: .running, detail: "/compactor", updatedAt: now, now: now))
        #expect(!SendConfirm.hookCompacting(event: "UserPromptSubmit", state: .idle, detail: "/compact", updatedAt: now, now: now))
        #expect(!SendConfirm.hookCompacting(event: "Stop", state: .running, detail: "/compact", updatedAt: now, now: now))
        #expect(!SendConfirm.hookCompacting(event: "UserPromptSubmit", state: .running, detail: "/compact",
                                            updatedAt: now.addingTimeInterval(-SendConfirm.compactStale - 1), now: now))
    }

    @Test func promptBoxHoldingTheText() {
        let rule = String(repeating: "─", count: 40)
        let text = "AppFactory: AppCore 00e376f'te iki teklif hatası var"
        #expect(SendConfirm.holds(text, screen: ["", rule, "> AppFactory: AppCore 00e376f'te iki teklif", rule, "  ? for shortcuts"]))
        #expect(SendConfirm.holds(text, screen: ["", rule, "> [Pasted text #1 +12 lines]", rule]))
        #expect(!SendConfirm.holds(text, screen: ["", rule, ">", rule]))
        // A placeholder above the box (history), or inside someone's own draft, isn't this text.
        #expect(!SendConfirm.holds(text, screen: ["> [Pasted text #1 +12 lines]", rule, ">", rule]))
        #expect(!SendConfirm.holds(text, screen: ["", rule, "> see [Pasted text #2 +3 lines] and fix it", rule]))
        #expect(!SendConfirm.holds(text, screen: ["✻ Working… (esc to interrupt)", rule, "> AppFactory: AppCore", rule]))
    }

    @Test func afterTheWindow() {
        #expect(SendConfirm.afterWindow(holdsText: true, sessionMovedOn: false) == .queued)
        #expect(SendConfirm.afterWindow(holdsText: true, sessionMovedOn: true) == .queued)
        #expect(SendConfirm.afterWindow(holdsText: false, sessionMovedOn: false) == .queued)
        #expect(SendConfirm.afterWindow(holdsText: false, sessionMovedOn: true) == .unconfirmed)
    }
}
