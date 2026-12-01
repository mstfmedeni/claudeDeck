import Foundation
import Testing
@testable import ClaudeDeckCore

/// The inbox's own badge on the wire (`RemoteInbox.openMessages`): decisions have their own
/// place again, so the inbox row counts only unread needs-action messages; `badge` keeps both
/// for the app icon and older phones.
@Suite struct InboxDecisionsBadgeTests {
    static let page = RemoteInboxPage(messages: [])

    @Test func aNewMacSendsTheInboxOnlyCount() throws {
        let inbox = RemoteInbox(page: Self.page, seenUntil: .distantPast, unread: 3, badge: 5, openMessages: 2)
        let decoded = try JSONDecoder().decode(RemoteInbox.self, from: JSONEncoder().encode(inbox))
        #expect(decoded.openMessages == 2)
        #expect(decoded.badge == 5)
        #expect(decoded.inboxBadge(pendingDecisions: 3) == 2)
    }

    /// An older Mac (0.6.39) sends no `openMessages`: the badge without the pending decisions.
    @Test func anOlderMacsBadgeLosesThePendingDecisions() throws {
        let inbox = RemoteInbox(page: Self.page, seenUntil: .distantPast, unread: 3, badge: 5)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(inbox)) as? [String: Any])
        json.removeValue(forKey: "openMessages")
        let decoded = try JSONDecoder().decode(RemoteInbox.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.openMessages == nil)
        #expect(decoded.inboxBadge(pendingDecisions: 3) == 2)
        #expect(decoded.inboxBadge(pendingDecisions: 9) == 0)
    }

    /// An older phone decodes a new Mac's inbox: the extra key is ignored.
    @Test func anOlderPhoneIgnoresTheNewKey() throws {
        struct OldInbox: Decodable { var badge: Int; var unread: Int }
        let inbox = RemoteInbox(page: Self.page, seenUntil: .distantPast, unread: 1, badge: 4, openMessages: 1)
        let old = try JSONDecoder().decode(OldInbox.self, from: JSONEncoder().encode(inbox))
        #expect(old.badge == 4)
    }
}
