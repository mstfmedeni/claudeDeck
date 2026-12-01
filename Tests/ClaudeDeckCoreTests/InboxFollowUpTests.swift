import Foundation
import Testing
@testable import ClaudeDeckCore

/// Follow-ups: posts with `--ref m_…` belong to that message (counts, `inbox get`).
@Suite struct InboxFollowUpTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    static func message(_ id: String, at offset: TimeInterval, ref: String? = nil, done: Bool = false) -> InboxMessage {
        var message = InboxMessage(id: id, kind: .post, sessionID: nil, session: "s", projectID: nil, project: "p", title: "t \(id)",
                                   body: "b \(id)", needsAction: true, ref: ref, createdAt: base.addingTimeInterval(offset))
        message.done = done
        return message
    }

    static let messages = [
        message("m_a", at: 0),
        message("m_c", at: 30, ref: "M_A"),
        message("m_b", at: 20, ref: "m_a", done: true),
        message("m_d", at: 40, ref: "d_1234"),
        message("m_e", at: 50, ref: "m_gone"),
    ]

    @Test func followUpsAreOldestFirstAndIgnoreCase() {
        #expect(InboxQuery.followUps(of: "m_a", in: Self.messages).map(\.id) == ["m_b", "m_c"])
        #expect(InboxQuery.followUps(of: "m_b", in: Self.messages).isEmpty)
    }

    @Test func countsOnlyMessagesThatExist() {
        let counts = InboxQuery.followUpCounts(Self.messages)
        #expect(counts == ["m_a": 2])
    }

    @Test func getsJSONKeepsTheMessageKeysAndAddsFollowUps() throws {
        let thread = InboxThread(message: Self.messages[0], followUps: InboxQuery.followUps(of: "m_a", in: Self.messages))
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(thread)) as? [String: Any])
        #expect(object["id"] as? String == "m_a")
        #expect(object["title"] as? String == "t m_a")
        #expect(object["replies"] != nil)
        let followUps = try #require(object["followUps"] as? [[String: Any]])
        #expect(followUps.map { $0["id"] as? String } == ["m_b", "m_c"])
        // An older reader decodes it as a plain message.
        let plain = try JSONDecoder().decode(InboxMessage.self, from: JSONEncoder().encode(thread))
        #expect(plain.id == "m_a")
    }

    @Test func getsTextListsTheFollowUps() {
        let text = OwnerInbox.text(Self.messages[0], followUps: InboxQuery.followUps(of: "m_a", in: Self.messages))
        #expect(text.contains("=== follow-up m_b · t m_b · done"))
        #expect(text.contains("=== follow-up m_c · t m_c · needs action"))
        #expect(text.contains("b m_c"))
        #expect(OwnerInbox.text(Self.messages[0], followUps: []) == OwnerInbox.text(Self.messages[0]))
    }
}
