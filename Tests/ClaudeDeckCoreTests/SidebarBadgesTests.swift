import Foundation
import Testing
@testable import ClaudeDeckCore

/// The sidebar's three owner badges (0.6.104): Inbox = open needs-action messages (read or not),
/// Decisions = pending decisions, Portfolio = plain owner waits; each item counts once, and the
/// app icon / dock is their sum. Plus the weekly "still valid?" check to the item's session.
@Suite struct SidebarBadgesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 24 * 3600) }

    private func decision(_ id: String, at: Date) -> OwnerDecision {
        OwnerDecision(id: id, question: "Fiyat değişsin mi?", options: ["Evet", "Hayır"], recommended: nil, context: nil,
                      projectID: nil, project: "Flore", sessionID: UUID(), session: "lead", createdAt: at)
    }

    private func message(_ id: String, needsAction: Bool = true, read: Bool = false, at: Date) -> InboxMessage {
        var message = InboxMessage(id: id, kind: .post, sessionID: UUID(), session: "lead", projectID: UUID(), project: "Flore",
                                   title: "Onay", body: "", needsAction: needsAction, createdAt: at)
        message.read = read
        return message
    }

    @Test func inboxCountsOpenMessagesReadOrNot() {
        let inbox = InboxBook(messages: [message("m_1", read: true, at: ago(1)), message("m_2", at: ago(1)),
                          message("m_3", needsAction: false, at: ago(1)), message("m_4", needsAction: false, read: true, at: ago(1))])
        #expect(inbox.openCount == 2)
        #expect(inbox.unreadInfoCount == 1)
    }

    @Test func eachItemCountsOnceAndTheBadgesAddUp() {
        var app = PortfolioApp(projectID: UUID(), project: "Flore")
        app.waits.append(PortfolioWait(id: "w_d", on: .owner, text: "Fiyat", ref: "d_1", since: ago(3))) // folds into d_1
        app.waits.append(PortfolioWait(id: "w_m", on: .owner, text: "Metin", ref: "m_1", since: ago(3))) // folds into m_1
        app.waits.append(PortfolioWait(id: "w_p", on: .owner, text: "Logo", since: ago(3)))             // plain
        app.waits.append(PortfolioWait(id: "w_a", on: .apple, text: "İnceleme", since: ago(3)))         // not the owner's
        let messages = [message("m_1", read: true, at: ago(2)), message("m_2", needsAction: false, at: ago(2))]
        let items = OwnerWaiting.items(apps: [app], decisions: [decision("d_1", at: ago(2))], messages: messages)
        let plain = OwnerWaiting.plainWaits(items)
        #expect(plain.map(\.id) == ["w_p"])
        let decisions = items.filter { $0.kind == .decision }.count
        let inbox = items.filter { $0.kind == .message }.count
        #expect(decisions == 1 && inbox == 1)
        #expect(decisions + inbox + plain.count == items.count) // the dock / app icon
    }

    @Test func thePhoneReadsThePlainWaitsFromOwner() throws {
        let items = [OwnerWaitItem(kind: .decision, id: "d_1", title: "a", projectID: nil, project: "", since: ago(9)),
                     OwnerWaitItem(kind: .wait, id: "w_1", title: "b", projectID: nil, project: "", since: ago(9)),
                     OwnerWaitItem(kind: .wait, id: "w_2", title: "c", projectID: nil, project: "", since: ago(0))]
        let remote = RemotePortfolio(apps: [], owner: items, overdueDays: 2, overdue: 2)
        let decoded = try JSONDecoder().decode(RemotePortfolio.self, from: JSONEncoder().encode(remote))
        #expect(decoded.waitBadge == 2)
        #expect(decoded.waitsOverdue(now: now) == 1)
    }

    @Test func staleItemsAreAskedOnceAWeek() {
        let items = [OwnerWaitItem(kind: .message, id: "m_old", title: "Eski \"iş\"", projectID: nil, project: "", since: ago(10)),
                     OwnerWaitItem(kind: .decision, id: "d_old", title: "Karar", projectID: nil, project: "", since: ago(8)),
                     OwnerWaitItem(kind: .wait, id: "w_new", title: "Yeni", projectID: nil, project: "", since: ago(2))]
        #expect(OwnerWaiting.staleDue(items, asked: [:], now: now).map(\.id) == ["m_old", "d_old"])
        #expect(OwnerWaiting.staleDue(items, asked: [:], limit: 1, now: now).map(\.id) == ["m_old"])
        // Asked 3 days ago: not yet; 7 days ago: again.
        #expect(OwnerWaiting.staleDue(items, asked: ["m_old": ago(3)], now: now).map(\.id) == ["d_old"])
        #expect(OwnerWaiting.staleDue(items, asked: ["m_old": ago(7), "d_old": ago(1)], now: now).map(\.id) == ["m_old"])
        // Closed items drop out of the asked map.
        #expect(OwnerWaiting.prunedStaleAsked(["m_old": ago(1), "m_gone": ago(1)], items: items).keys.sorted() == ["m_old"])
        let text = OwnerWaiting.staleText(Array(items.prefix(2)), now: now)
        #expect(text.contains("claudedeck inbox done m_old") && text.contains("(10 days)"))
        #expect(text.contains("claudedeck decision cancel d_old") && text.contains("(8 days)"))
        #expect(text.contains("Eski"))
    }

    @Test func theAskedMapIsStored() throws {
        var book = PortfolioBook()
        book.staleAsked = ["m_1": now]
        let decoded = try JSONDecoder().decode(PortfolioBook.self, from: JSONEncoder().encode(book))
        #expect(decoded.staleAsked == ["m_1": now])
        let old = try JSONDecoder().decode(PortfolioBook.self, from: Data("{\"apps\":[]}".utf8))
        #expect(old.staleAsked.isEmpty)
    }
}
