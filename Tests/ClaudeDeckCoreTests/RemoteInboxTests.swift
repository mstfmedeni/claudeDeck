import Foundation
import Testing
@testable import ClaudeDeckCore

/// The Owner Inbox on the phone: the snapshot's window, pages, whole messages, the new messages
/// on the wire, and mixed versions (an older Mac sends no inbox; an older phone ignores it).
@Suite struct RemoteInboxTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    static func message(_ n: Int, body: String = "body", needsAction: Bool = false, at offset: TimeInterval? = nil) -> InboxMessage {
        InboxMessage(id: String(format: "m_%010d", n), kind: .post, sessionID: UUID(), session: "s", projectID: nil, project: "p",
                     title: "t\(n)", body: body, needsAction: needsAction, createdAt: base.addingTimeInterval(offset ?? TimeInterval(n * 60)))
    }

    static func book(_ messages: [InboxMessage]) -> InboxBook {
        var book = InboxBook()
        for message in messages { book.add(message, now: base) }
        return book
    }

    static func roundTrip(_ message: RemoteMessage) throws -> RemoteMessage? {
        try RemoteMessage.decode(message.frame())
    }

    // MARK: Versions

    @Test func anOlderHostSendsNoInbox() throws {
        guard case .snapshot(let snapshot)? = try RemoteCompatibilityTests.decode(RemoteCompatibilityTests.snapshotFrom059) else {
            Issue.record("not a snapshot"); return
        }
        #expect(snapshot.inbox == nil)
        #expect(!snapshot.supports(RemoteSnapshot.Feature.inbox))
    }

    @Test func theInboxFeatureIsAdvertised() {
        #expect(RemoteSnapshot.Feature.all.contains(RemoteSnapshot.Feature.inbox))
        #expect(RemoteSnapshot.Feature.inbox == "inbox")
    }

    /// An older phone's snapshot type has no `inbox`: the key is skipped and the rest reads.
    @Test func anOlderPhoneIgnoresTheInbox() throws {
        struct OlderSnapshot: Decodable { var hostName: String; var sessions: [RemoteSession]; var decisions: [OwnerDecision]? }
        enum OlderMessage: Decodable { case snapshot(OlderSnapshot) }
        var snapshot = RemoteSnapshot(hostName: "mac", sessions: [])
        snapshot.features = RemoteSnapshot.Feature.all
        snapshot.inbox = RemoteInbox(page: RemoteInbox.window(Self.book([Self.message(1)])), seenUntil: Self.base, unread: 1, badge: 0)
        let frame = try RemoteMessage.snapshot(snapshot).frame()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard case .snapshot(let older) = try decoder.decode(OlderMessage.self, from: frame.payload) else { return }
        #expect(older.hostName == "mac")
    }

    @Test func aSnapshotCarriesTheInbox() throws {
        var snapshot = RemoteSnapshot(hostName: "mac", sessions: [])
        snapshot.features = RemoteSnapshot.Feature.all
        var message = Self.message(1, needsAction: true)
        message.replies = [InboxReply(id: "r_0000000001", at: Self.base, from: .owner, text: "ok", delivery: "queued")]
        let target = UUID()
        snapshot.inbox = RemoteInbox(page: RemoteInboxPage(messages: [message], cut: ["m_0000000001"], hasMoreBefore: true),
                                     seenUntil: Self.base, unread: 3, badge: 2, mirrored: [target], defaultTarget: target,
                                     targets: [target], noReply: [])
        guard case .snapshot(let back)? = try Self.roundTrip(.snapshot(snapshot)) else { Issue.record("not a snapshot"); return }
        #expect(back == snapshot)
        #expect(back.inbox?.page.messages.first?.replies.first?.delivery == "queued")
    }

    @Test func everyInboxMessageRoundTrips() throws {
        let messages: [RemoteMessage] = [
            .inboxPageRequest(before: Self.base, limit: 30),
            .inboxPage(before: Self.base, page: RemoteInboxPage(messages: [Self.message(2)], cut: [], hasMoreBefore: false)),
            .inboxGet(id: "m_0000000002"),
            .inboxMessage(id: "m_0000000002", message: Self.message(2)),
            .inboxMessage(id: "m_0000000009", message: nil),
            .inboxReply(requestID: UUID(), id: "m_0000000002", text: "Evet, devam"),
            .inboxCompose(requestID: UUID(), sessionID: UUID(), text: "Yeni iş"),
            .inboxResult(requestID: UUID(), messageID: "m_0000000002", error: nil),
            .inboxResult(requestID: UUID(), messageID: nil, error: "no"),
            .inboxDone(id: "m_0000000002", done: true),
            .inboxSeen(until: Self.base),
            .inboxMirror(sessionID: UUID(), on: true),
        ]
        for message in messages {
            #expect(try Self.roundTrip(message) == message)
        }
    }

    /// What an older Mac does with a new message it can't decode: the channel skips it (it
    /// decodes with `try?`), so a phone only sends them to Macs with the feature anyway.
    @Test func anUnknownMessageDoesNotDecode() {
        let frame = RemoteFrame(kind: RemoteFrameKind.message.rawValue, payload: Data(#"{"inboxTeleport":{"id":"m_1"}}"#.utf8))
        #expect((try? RemoteMessage.decode(frame)) == nil)
    }

    // MARK: The window

    @Test func theWindowHasTheNewestAndEveryOpenMessage() {
        // 60 messages; the oldest needs action.
        var messages = (1...60).map { Self.message($0) }
        messages[0].needsAction = true
        let page = RemoteInbox.window(Self.book(messages), limit: 10)
        let ids = page.messages.map(\.id)
        #expect(ids.count == 11)
        #expect(ids.contains("m_0000000001"))
        #expect(ids.contains("m_0000000060"))
        #expect(!ids.contains("m_0000000050"))
        #expect(page.hasMoreBefore)
        // Oldest first.
        #expect(page.messages.map(\.createdAt) == page.messages.map(\.createdAt).sorted())
    }

    @Test func aNewAnswerBringsAnOldMessageBack() {
        var book = Self.book((1...20).map { Self.message($0) })
        book.addReply("m_0000000001", InboxReply(at: Self.base.addingTimeInterval(100_000), from: .session, text: "answer"))
        let page = RemoteInbox.window(book, limit: 5)
        #expect(page.messages.map(\.id).contains("m_0000000001"))
    }

    @Test func longTextsAreCutAndNamed() {
        var message = Self.message(1, body: String(repeating: "x", count: 10_000))
        for n in 0..<20 {
            message.replies.append(InboxReply(id: String(format: "r_%010d", n), at: Self.base, from: .session,
                                              text: n == 19 ? String(repeating: "y", count: 5_000) : "short"))
        }
        let page = RemoteInbox.window(Self.book([message, Self.message(2)]))
        let cut = page.messages[0]
        #expect(cut.body.count == RemoteInbox.maxText + 1)
        #expect(cut.replies.count == RemoteInbox.maxReplies)
        #expect(cut.replies.last?.text.count == RemoteInbox.maxText + 1)
        #expect(page.cut.contains("m_0000000001"))
        #expect(page.cut.contains("r_0000000019"))
        #expect(!page.cut.contains("m_0000000002"))
        #expect(!page.hasMoreBefore)
    }

    @Test func theWindowStaysUnderItsBudget() throws {
        let messages = (1...200).map { Self.message($0, body: String(repeating: "é", count: 3_000)) }
        let page = RemoteInbox.window(Self.book(messages), limit: 200, maxBytes: 100_000)
        let bytes = page.messages.reduce(0) { $0 + $1.body.utf8.count }
        #expect(bytes <= 100_000)
        #expect(!page.messages.isEmpty)
        #expect(page.hasMoreBefore)
        // The newest went in first.
        #expect(page.messages.last?.id == "m_0000000200")
        // And the whole snapshot fits in a frame with room to spare.
        var snapshot = RemoteSnapshot(hostName: "mac", sessions: [])
        snapshot.inbox = RemoteInbox(page: RemoteInbox.window(Self.book(messages)), seenUntil: Self.base, unread: 0, badge: 0)
        #expect(try RemoteMessage.snapshot(snapshot).frame().payload.count < RemoteFrame.maxPayload / 4)
    }

    @Test func pagesGoBackInTime() {
        let book = Self.book((1...50).map { Self.message($0) })
        let window = RemoteInbox.window(book, limit: 10)
        let oldest = window.messages.map(\.updatedAt).min()!
        let page = RemoteInbox.page(book, before: oldest, limit: 30)
        #expect(page.messages.count == 30)
        #expect(page.messages.allSatisfy { $0.updatedAt < oldest })
        #expect(page.messages.last?.id == "m_0000000040")
        #expect(page.hasMoreBefore)
        let last = RemoteInbox.page(book, before: page.messages.map(\.updatedAt).min()!, limit: 30)
        #expect(last.messages.count == 10)
        #expect(!last.hasMoreBefore)
    }

    @Test func aWholeMessageFitsInAFrame() {
        var message = Self.message(1, body: String(repeating: "x", count: 50_000))
        for n in 0..<100 { message.replies.append(InboxReply(id: "r_\(n)", at: Self.base, from: .session, text: String(repeating: "y", count: 30_000))) }
        let whole = RemoteInbox.whole(message, maxBytes: 1_000_000)
        #expect(whole.body.count == 50_000)
        #expect(whole.body.utf8.count + whole.replies.reduce(0) { $0 + $1.text.utf8.count } <= 1_000_000)
        // The newest entries stay.
        #expect(whole.replies.last?.id == "r_99")
        let small = Self.message(2)
        #expect(RemoteInbox.whole(small) == small)
    }

    @Test func mergedPrefersTheNewerCopy() {
        var old = Self.message(1)
        old.done = false
        var new = old
        new.done = true
        let merged = RemoteInboxPage.merged([old, Self.message(0)], [new])
        #expect(merged.map(\.id) == ["m_0000000000", "m_0000000001"])
        #expect(merged[1].done)
    }

    // MARK: Push

    @Test func anInboxPushCarriesItsMessageAndTheBadge() throws {
        let data = APNs.noticePayload(title: "Owner Inbox", subtitle: "mac", body: "b", threadID: "inbox", sound: true,
                                      info: ["inbox": "m_0000000001"], badge: 3)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["inbox"] as? String == "m_0000000001")
        let aps = try #require(json["aps"] as? [String: Any])
        #expect(aps["badge"] as? Int == 3)
        #expect(aps["thread-id"] as? String == "inbox")
        // Other notices are as before: only `aps`.
        let plain = try #require(try JSONSerialization.jsonObject(with: APNs.noticePayload(title: "t", subtitle: nil, body: "b", threadID: "x", sound: false)) as? [String: Any])
        #expect(Array(plain.keys) == ["aps"])
        #expect((plain["aps"] as? [String: Any])?["badge"] == nil)
    }
}
