import Foundation
import Testing
@testable import ClaudeDeckCore

/// A session's decisions and needs-action posts in its own conversation: which belong to it,
/// where they go among the messages by time, and the pending bar's count.
@Suite struct SessionAsidesTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)
    static let session = UUID()
    static let other = UUID()

    static func decision(_ id: String, at offset: TimeInterval, session: UUID? = Self.session,
                         status: OwnerDecision.Status = .pending) -> OwnerDecision {
        var decision = OwnerDecision(id: id, question: "q \(id)?", options: ["A", "B"], recommended: "A", context: nil, projectID: nil,
                                     project: "p", sessionID: session, session: "s", createdAt: base.addingTimeInterval(offset))
        decision.status = status
        if status == .answered { decision.answer = "A" }
        return decision
    }

    static func post(_ id: String, at offset: TimeInterval, session: UUID? = Self.session, needsAction: Bool = true,
                     kind: InboxMessage.Kind = .post, done: Bool = false) -> InboxMessage {
        var message = InboxMessage(id: id, kind: kind, sessionID: session, session: "s", projectID: nil, project: "p", title: "t \(id)",
                                   body: "", needsAction: needsAction, createdAt: base.addingTimeInterval(offset))
        message.done = done
        return message
    }

    static func entries(_ offsets: [TimeInterval?]) -> [(id: String, date: Date?)] {
        offsets.enumerated().map { (id: "e\($0.offset)", date: $0.element.map { base.addingTimeInterval($0) }) }
    }

    // MARK: Whose

    @Test func onlyTheSessionsOwnDecisionsOldestFirstOnce() {
        let all = [Self.decision("d_2", at: 20), Self.decision("d_x", at: 5, session: Self.other), Self.decision("d_1", at: 10),
                   Self.decision("d_nil", at: 1, session: nil), Self.decision("d_2", at: 20, status: .answered)]
        let mine = SessionAsides.decisions(all, session: Self.session)
        #expect(mine.map(\.id) == ["d_1", "d_2"])
        // The first copy wins (the fresher list comes first).
        #expect(mine.last?.isPending == true)
    }

    @Test func onlyOpenNeedsActionPostsFromTheSession() {
        let messages = [Self.post("m_1", at: 1), Self.post("m_info", at: 2, needsAction: false),
                        Self.post("m_owner", at: 3, kind: .owner), Self.post("m_done", at: 4, done: true),
                        Self.post("m_other", at: 5, session: Self.other)]
        #expect(SessionAsides.posts(messages, session: Self.session).map(\.id) == ["m_1"])
        #expect(SessionAsides.posts(messages, session: Self.session, includeDone: true).map(\.id) == ["m_1", "m_done"])
    }

    // MARK: Placement

    @Test func aDecisionGoesAfterTheLastMessageNotNewerThanIt() {
        let asides = [ConversationAside.decision(Self.decision("d_1", at: 15)), .decision(Self.decision("d_2", at: 40))]
        let placement = SessionAsides.place(asides, among: Self.entries([0, 10, 20, 30]))
        #expect(placement.leading.isEmpty)
        #expect(placement.after["e1"]?.map(\.id) == ["d_1"])
        #expect(placement.after["e3"]?.map(\.id) == ["d_2"])
        #expect(placement.anchors == ["e1", "e3"])
    }

    @Test func equalTimesGoAfterTheMessage() {
        let placement = SessionAsides.place([.decision(Self.decision("d_1", at: 10))], among: Self.entries([0, 10, 10, 20]))
        #expect(placement.after["e2"]?.map(\.id) == ["d_1"])
    }

    @Test func anUndatedEntryTakesThePreviousDate() {
        // e1 has no date: as old as e0, so a decision at 5 follows it, not e0.
        let placement = SessionAsides.place([.decision(Self.decision("d_1", at: 5))], among: Self.entries([0, nil, 10]))
        #expect(placement.after["e1"]?.map(\.id) == ["d_1"])
    }

    @Test func severalAfterOneEntryKeepTheirOrder() {
        let asides = [ConversationAside.post(Self.post("m_1", at: 7)), .decision(Self.decision("d_1", at: 6))]
        let placement = SessionAsides.place(asides, among: Self.entries([0, 10]))
        #expect(placement.after["e0"]?.map(\.id) == ["d_1", "m_1"])
    }

    @Test func olderThanEverythingGoesOnTopWhenNothingIsEarlier() {
        let asides = [ConversationAside.decision(Self.decision("d_old", at: -50, status: .answered))]
        #expect(SessionAsides.place(asides, among: Self.entries([0, 10])).leading.map(\.id) == ["d_old"])
        // An empty conversation: everything on top.
        #expect(SessionAsides.place(asides, among: []).leading.map(\.id) == ["d_old"])
    }

    @Test func withEarlierEntriesUndrawnOnlyWaitingOnesGoOnTop() {
        let asides = [ConversationAside.decision(Self.decision("d_pending", at: -50)),
                      .decision(Self.decision("d_answered", at: -40, status: .answered)),
                      .post(Self.post("m_open", at: -30))]
        let placement = SessionAsides.place(asides, among: Self.entries([0, 10]), hasEarlier: true)
        #expect(placement.leading.map(\.id) == ["d_pending", "m_open"])
        #expect(placement.after.isEmpty)
    }

    @Test func asidesMixDecisionsAndPostsByTime() {
        let asides = SessionAsides.asides(decisions: [Self.decision("d_1", at: 20), Self.decision("d_o", at: 1, session: Self.other)],
                                          messages: [Self.post("m_1", at: 10)], session: Self.session)
        #expect(asides.map(\.id) == ["m_1", "d_1"])
    }

    // MARK: Pending bar

    @Test func theBarCountsPendingAndPointsAtTheOldest() {
        let decisions = [Self.decision("d_3", at: 30), Self.decision("d_1", at: 10), Self.decision("d_0", at: 0, status: .answered),
                         Self.decision("d_c", at: 5, status: .cancelled), Self.decision("d_x", at: 1, session: Self.other)]
        let bar = SessionAsides.pending(decisions: decisions, messages: [Self.post("m_1", at: 2)], session: Self.session)
        #expect(bar.decisions == 2)
        #expect(bar.posts == 1)
        // A pending decision first, even when a post is older.
        #expect(bar.oldestID == "d_1")
        #expect(bar.oldestTitle == "q d_1?")
    }

    @Test func theBarFallsBackToTheOldestPostAndIsEmptyWithNothingWaiting() {
        let bar = SessionAsides.pending(decisions: [], messages: [Self.post("m_2", at: 20), Self.post("m_1", at: 10)], session: Self.session)
        #expect(bar.oldestID == "m_1")
        let none = SessionAsides.pending(decisions: [Self.decision("d_0", at: 0, status: .answered)], session: Self.session)
        #expect(none.isEmpty)
        #expect(none.oldestID == nil)
    }
}
