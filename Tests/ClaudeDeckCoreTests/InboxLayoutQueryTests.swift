import Foundation
import Testing
@testable import ClaudeDeckCore

/// The inbox conversation's shared layout (day separators, one header per run) and what it
/// shows (All / Open / Unread, a project, search, the open list, unread per project).
@Suite struct InboxLayoutQueryTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)
    static let session = UUID()
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func message(_ id: String, at offset: TimeInterval, session: UUID? = Self.session, project: String = "p",
                        title: String = "t", body: String = "", needsAction: Bool = false, kind: InboxMessage.Kind = .post,
                        ref: String? = nil) -> InboxMessage {
        InboxMessage(id: id, kind: kind, sessionID: session, session: "s", projectID: nil, project: project, title: title,
                     body: body, needsAction: needsAction, ref: ref, createdAt: base.addingTimeInterval(offset))
    }

    static func decision(_ id: String, at offset: TimeInterval, project: String = "p", question: String = "q?") -> OwnerDecision {
        OwnerDecision(id: id, question: question, options: ["A", "B"], recommended: nil, context: "ctx", projectID: nil, project: project,
                      sessionID: nil, session: "s", createdAt: base.addingTimeInterval(offset))
    }

    // MARK: Layout

    @Test func aRunFromOneSenderHasOneHeader() {
        let entries: [InboxTimelineEntry] = [
            .message(Self.message("m_1", at: 0)),
            .message(Self.message("m_2", at: 60)),
            .message(Self.message("m_3", at: 60 + InboxLayout.groupWindow + 1)),
        ]
        let rows = InboxLayout.rows(entries, calendar: Self.calendar)
        let headers = rows.compactMap { row -> Bool? in if case .entry(_, let header) = row { header } else { nil } }
        #expect(headers == [true, false, true])
        #expect(rows.filter { if case .day = $0 { true } else { false } }.count == 1)
    }

    @Test func anotherSenderOrTheOwnerStartsANewHeader() {
        var owner = Self.message("m_2", at: 30)
        owner.kind = .owner
        let entries: [InboxTimelineEntry] = [
            .message(Self.message("m_1", at: 0)),
            .message(owner),
            .message(Self.message("m_3", at: 40, session: UUID())),
            .decision(Self.decision("d_1", at: 50)),
            .decision(Self.decision("d_2", at: 55)),
        ]
        let headers = InboxLayout.rows(entries, calendar: Self.calendar).compactMap { row -> Bool? in
            if case .entry(_, let header) = row { header } else { nil }
        }
        #expect(headers == [true, true, true, true, true])
    }

    @Test func aNewDayGetsASeparatorAndAHeader() {
        let entries: [InboxTimelineEntry] = [
            .message(Self.message("m_1", at: 0)),
            .message(Self.message("m_2", at: 24 * 3600)),
        ]
        let rows = InboxLayout.rows(entries, calendar: Self.calendar)
        #expect(rows.count == 4)
        if case .entry(_, let header) = rows[3] { #expect(header) } else { Issue.record("not an entry") }
    }

    @Test func daysAreNamed() {
        let now = Self.base
        let calendar = Self.calendar
        #expect(InboxLayout.dayName(now, now: now, calendar: calendar) == .today)
        #expect(InboxLayout.dayName(now.addingTimeInterval(-24 * 3600), now: now, calendar: calendar) == .yesterday)
        if case .weekday = InboxLayout.dayName(now.addingTimeInterval(-3 * 24 * 3600), now: now, calendar: calendar) {} else { Issue.record("weekday") }
        if case .date = InboxLayout.dayName(now.addingTimeInterval(-10 * 24 * 3600), now: now, calendar: calendar) {} else { Issue.record("date") }
    }

    // MARK: Filters

    static var sample: (messages: [InboxMessage], decisions: [OwnerDecision], entries: [InboxTimelineEntry]) {
        var open = message("m_open", at: 0, project: "Alpha", title: "Mağaza metni", needsAction: true)
        open.replies = [InboxReply(at: base.addingTimeInterval(10), from: .owner, text: "A olsun"),
                        InboxReply(at: base.addingTimeInterval(20), from: .session, text: "Tamam, düzelttim")]
        var done = message("m_done", at: 100, project: "Beta", title: "Eski iş", needsAction: true)
        done.done = true
        done.read = true
        var read = message("m_read", at: 200, project: "Beta", title: "Rapor", body: "Doğru çalışıyor")
        read.read = true
        let messages = [open, done, read]
        var answered = decision("d_old", at: 300, project: "Alpha")
        answered.status = .answered
        answered.answer = "A"
        answered.answeredAt = base.addingTimeInterval(400)
        let decisions = [decision("d_new", at: 500, project: "Beta", question: "Redis mi?"), answered]
        let entries = InboxTimeline.entries(messages: messages, decisions: decisions, now: base.addingTimeInterval(600))
        return (messages, decisions, entries)
    }

    @Test func openKeepsOpenThreadsAndPendingDecisions() {
        let sample = Self.sample
        let ids = InboxQuery.apply(InboxFilter(scope: .open), to: sample.entries, seenUntil: .distantPast).map(\.id)
        #expect(ids.contains("m_open"))
        #expect(ids.contains("d_new"))
        #expect(!ids.contains("m_done") && !ids.contains("m_read") && !ids.contains("d_old"))
        // The open message's thread comes with it.
        #expect(ids.count == 4)
    }

    @Test func unreadUsesTheFlagAndTheReadMark() {
        let sample = Self.sample
        let seen = Self.base.addingTimeInterval(15)
        let ids = InboxQuery.apply(InboxFilter(scope: .unread), to: sample.entries, seenUntil: seen).map(\.id)
        // m_open is unread (its flag), its session answer is after the mark, the owner's reply never is.
        #expect(ids.contains("m_open"))
        #expect(ids.contains("d_new"))
        #expect(!ids.contains("m_read"))
        #expect(ids.count == 3)
    }

    @Test func aProjectFilterIgnoresCase() {
        let ids = InboxQuery.apply(InboxFilter(project: "beta"), to: Self.sample.entries, seenUntil: .distantPast).map(\.id)
        #expect(Set(ids) == ["m_done", "m_read", "d_new"])
    }

    @Test func unreadCountsPerProject() {
        let counts = InboxQuery.unreadByProject(Self.sample.entries, seenUntil: .distantPast)
        #expect(counts["Alpha"] == 2) // m_open and its answer
        #expect(counts["Beta"] == 1)  // d_new
    }

    // MARK: Search

    @Test func searchFoldsCaseAndAccents() {
        let words = InboxQuery.searchWords("magaza METNI")
        #expect(InboxQuery.matches("Mağaza metni taslağı", words: words))
        #expect(InboxQuery.matches("DOĞRU", words: InboxQuery.searchWords("dogru")))
        #expect(InboxQuery.matches("Işık", words: InboxQuery.searchWords("isik")))
        #expect(!InboxQuery.matches("Mağaza", words: InboxQuery.searchWords("mağaza metni")))
    }

    @Test func searchLooksInBodiesAnswersAndDecisions() {
        let entries = Self.sample.entries
        #expect(InboxQuery.apply(InboxFilter(search: "dogru calisiyor"), to: entries, seenUntil: .distantPast).map(\.id) == ["m_read"])
        #expect(InboxQuery.apply(InboxFilter(search: "düzelttim"), to: entries, seenUntil: .distantPast).count == 1)
        #expect(InboxQuery.apply(InboxFilter(search: "redis"), to: entries, seenUntil: .distantPast).map(\.id) == ["d_new"])
        #expect(InboxQuery.apply(InboxFilter(search: "  "), to: entries, seenUntil: .distantPast).count == entries.count)
    }

    // MARK: Open items

    @Test func theOpenListIsOldestFirst() {
        let sample = Self.sample
        let items = InboxQuery.openItems(messages: sample.messages, decisions: sample.decisions)
        #expect(items.map(\.id) == ["m_open", "d_new"])
        #expect(items.map(\.isDecision) == [false, true])
        #expect(items[0].origin == "Alpha · s")
    }

    @Test func answeredMeansTheSessionSpokeAfterTheOwner() {
        var message = Self.message("m_1", at: 0)
        #expect(!message.isAnswered)
        message.replies = [InboxReply(from: .owner, text: "a")]
        #expect(!message.isAnswered)
        message.replies.append(InboxReply(from: .session, text: "b"))
        #expect(message.isAnswered)
        message.replies.append(InboxReply(from: .owner, text: "c"))
        #expect(!message.isAnswered)
    }

    // MARK: Done scope

    @Test func doneScopeShowsDoneThreadsAndSettledDecisions() {
        var done = Self.message("m_1", at: 0, needsAction: true)
        done.done = true
        let open = Self.message("m_2", at: 10, needsAction: true)
        var settled = Self.decision("d_1", at: 20)
        settled.status = .answered
        let pending = Self.decision("d_2", at: 30)
        let reply = InboxReply(id: "r_1", at: Self.base.addingTimeInterval(5), from: .session, text: "ok")
        let entries: [InboxTimelineEntry] = [.message(done), .reply(done, reply), .message(open), .decision(settled), .decision(pending)]
        let shown = InboxQuery.apply(InboxFilter(scope: .done), to: entries, seenUntil: .distantPast).map(\.id)
        #expect(shown == ["m_1", "r_1", "d_1"])
        let narrowed = InboxQuery.apply(InboxFilter(scope: .done, project: "other"), to: entries, seenUntil: .distantPast)
        #expect(narrowed.isEmpty)
        #expect(InboxFilter.Scope(rawValue: "done") == .done)
    }

    // MARK: Seen gate (the badge survives a relaunch)

    @Test func launchRestoreAloneNeverMarksSeen() {
        var gate = InboxSeenGate()
        gate.appeared(at: Self.base)
        #expect(!gate.allowsSeen(visible: true, atBottom: true, active: true))
        // The window becoming key as part of the launch is not the owner reading.
        gate.activated(at: Self.base.addingTimeInterval(1))
        #expect(!gate.allowsSeen(visible: true, atBottom: true, active: true))
    }

    @Test func ownerActionOrALaterActivationArmsTheGate() {
        var acted = InboxSeenGate()
        acted.appeared(at: Self.base)
        acted.ownerActed()
        #expect(acted.allowsSeen(visible: true, atBottom: true, active: true))
        #expect(!acted.allowsSeen(visible: false, atBottom: true, active: true))
        #expect(!acted.allowsSeen(visible: true, atBottom: false, active: true))
        #expect(!acted.allowsSeen(visible: true, atBottom: true, active: false))

        var later = InboxSeenGate()
        later.appeared(at: Self.base)
        // A second appearance doesn't move the launch mark.
        later.appeared(at: Self.base.addingTimeInterval(60))
        later.activated(at: Self.base.addingTimeInterval(InboxSeenGate.launchGrace + 1))
        #expect(later.allowsSeen(visible: true, atBottom: true, active: true))

        var never = InboxSeenGate()
        never.activated(at: Self.base)
        #expect(!never.allowsSeen(visible: true, atBottom: true, active: true))
    }

    @Test func unreadOpenBadgeSurvivesAReloadWithoutSeen() throws {
        var book = InboxBook()
        book.add(Self.message("m_1", at: 0, needsAction: true), now: Self.base)
        #expect(book.unreadOpenCount == 1)
        let reloaded = try JSONDecoder().decode(InboxBook.self, from: JSONEncoder().encode(book))
        #expect(reloaded.unreadOpenCount == 1)
    }
}
