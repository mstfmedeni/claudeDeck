import Foundation

// What the Owner Inbox shows of its conversation (the Mac and the phone alike): All, Open
// (what waits on the owner) or Unread, one project, a search over titles and bodies; the open
// items listed on their own ("2 open ›"); unread counts per project; and follow-ups (posts
// with `--ref m_…`) grouped under the message they follow.

public struct InboxFilter: Equatable, Sendable {
    public enum Scope: String, CaseIterable, Sendable {
        /// Everything.
        case all
        /// Needs-action messages not done (with their threads) and pending decisions.
        case open
        /// What came from sessions that the owner hasn't read yet.
        case unread
        /// Done messages (with their threads) and settled decisions.
        case done
    }

    public var scope: Scope
    /// "" is every project.
    public var project: String
    /// Words that must all appear (any case, any accents); "" matches everything.
    public var search: String

    public init(scope: Scope = .all, project: String = "", search: String = "") {
        self.scope = scope
        self.project = project
        self.search = search
    }

    /// Anything narrowing the conversation (the filter button shows it).
    public var isNarrowed: Bool { scope != .all || !project.isEmpty }
    public var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// An item waiting on the owner (the open list).
public struct InboxOpenItem: Identifiable, Equatable, Sendable {
    /// The message (`m_…`) or decision (`d_…`) id: what the timeline scrolls to.
    public var id: String
    public var title: String
    /// "project · session".
    public var origin: String
    public var date: Date
    public var isDecision: Bool
}

public extension InboxMessage {
    /// The owner replied (or wrote it) and the session answered after his last word: shown as
    /// a small "Answered".
    var isAnswered: Bool {
        guard let lastOwner = replies.lastIndex(where: { $0.from == .owner }) else {
            return isFromOwner && replies.contains { $0.from == .session }
        }
        return replies[(lastOwner + 1)...].contains { $0.from == .session }
    }
}

public enum InboxQuery {
    /// `entries` narrowed by `filter`. `seenUntil`: the read mark (decisions and answers newer
    /// than it from sessions are unread; messages have their own read flag).
    public static func apply(_ filter: InboxFilter, to entries: [InboxTimelineEntry], seenUntil: Date) -> [InboxTimelineEntry] {
        let project = filter.project.trimmingCharacters(in: .whitespaces)
        let words = searchWords(filter.search)
        return entries.filter { entry in
            if !project.isEmpty, entry.project.caseInsensitiveCompare(project) != .orderedSame { return false }
            switch filter.scope {
            case .all: break
            case .open: if !isOpenThread(entry) { return false }
            case .unread: if !isUnread(entry, seenUntil: seenUntil) { return false }
            case .done: if !isDoneThread(entry) { return false }
            }
            return words.isEmpty || matches(entry, words: words)
        }
    }

    /// Open: an open message and its thread, or a pending decision.
    static func isOpenThread(_ entry: InboxTimelineEntry) -> Bool {
        switch entry {
        case .message(let message), .reply(let message, _): message.isOpen
        case .decision(let decision): decision.isPending
        }
    }

    /// Done: a done message and its thread, or a decision no longer pending.
    static func isDoneThread(_ entry: InboxTimelineEntry) -> Bool {
        switch entry {
        case .message(let message), .reply(let message, _): message.done
        case .decision(let decision): !decision.isPending
        }
    }

    /// Unread: a session's message not read yet, a session's answer or a decision newer than
    /// the read mark. The owner's own entries never are.
    public static func isUnread(_ entry: InboxTimelineEntry, seenUntil: Date) -> Bool {
        switch entry {
        case .message(let message): !message.isFromOwner && !message.read
        case .reply(_, let reply): reply.from == .session && reply.at > seenUntil
        case .decision(let decision): decision.isPending && decision.createdAt > seenUntil
        }
    }

    // MARK: Search

    /// The query's words, folded (case and accents: "karar" finds "Karar", "dogru" "doğru").
    public static func searchWords(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ı", with: "i")
    }

    /// Every word appears in `text` (folded).
    public static func matches(_ text: String, words: [String]) -> Bool {
        let folded = fold(text)
        return words.allSatisfy { folded.contains($0) }
    }

    /// The text a search looks in: a message's id, title and body, an answer's or reply's text
    /// (with its message's id and title), a decision's id, question, context, options and answer.
    public static func searchText(_ entry: InboxTimelineEntry) -> String {
        switch entry {
        case .message(let message): [message.id, message.title, message.body, message.session, message.project].joined(separator: "\n")
        case .reply(let message, let reply): [message.id, message.title, reply.text].joined(separator: "\n")
        case .decision(let decision):
            ([decision.id, decision.question, decision.context ?? "", decision.answer ?? "", decision.project] + decision.options).joined(separator: "\n")
        }
    }

    static func matches(_ entry: InboxTimelineEntry, words: [String]) -> Bool {
        matches(searchText(entry), words: words)
    }

    // MARK: Open items and counts

    /// Needs-action messages not done and pending decisions, oldest first (what "N open" lists).
    public static func openItems(messages: [InboxMessage], decisions: [OwnerDecision]) -> [InboxOpenItem] {
        let fromMessages = messages.filter(\.isOpen).map {
            InboxOpenItem(id: $0.id, title: $0.title, origin: $0.origin, date: $0.createdAt, isDecision: false)
        }
        let fromDecisions = decisions.filter(\.isPending).map {
            InboxOpenItem(id: $0.id, title: $0.question, origin: $0.origin, date: $0.createdAt, isDecision: true)
        }
        return (fromMessages + fromDecisions).sorted { $0.date < $1.date }
    }

    /// Unread entries per project name ("" for none), for the filter's project menu.
    public static func unreadByProject(_ entries: [InboxTimelineEntry], seenUntil: Date) -> [String: Int] {
        entries.reduce(into: [:]) { counts, entry in
            if isUnread(entry, seenUntil: seenUntil) { counts[entry.project, default: 0] += 1 }
        }
    }

    /// Projects with something in the inbox, by name.
    public static func projects(messages: [InboxMessage], decisions: [OwnerDecision]) -> [String] {
        Array(Set(messages.map(\.project) + decisions.map(\.project))).filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Follow-ups

    /// Messages posted with `--ref id` (follow-ups of it), oldest first.
    public static func followUps(of id: String, in messages: [InboxMessage]) -> [InboxMessage] {
        messages.filter { $0.ref?.caseInsensitiveCompare(id) == .orderedSame && $0.id.caseInsensitiveCompare(id) != .orderedSame }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Follow-up counts by the message they follow (only messages that exist in `messages`).
    public static func followUpCounts(_ messages: [InboxMessage]) -> [String: Int] {
        let ids = Set(messages.map { $0.id.lowercased() })
        return messages.reduce(into: [:]) { counts, message in
            guard let ref = message.ref?.lowercased(), ref.hasPrefix("m_"), ids.contains(ref), ref != message.id.lowercased() else { return }
            counts[ref, default: 0] += 1
        }
    }
}

/// When the inbox may mark what's on screen read. Launching the app (the main window restored
/// in Inbox or Both mode, or the Owner Inbox window restored) puts the conversation on screen,
/// at its end, in an active window: that alone used to mark every message read, so the unread
/// badge was gone after each relaunch. Now the owner has to have done something with the inbox
/// since launch first: shown it (Sessions to Inbox), scrolled or clicked in it, sent from it, or
/// come back to the app a moment after it appeared.
public struct InboxSeenGate: Equatable, Sendable {
    /// The owner acted on the inbox since launch.
    public private(set) var armed = false
    /// When an inbox view first appeared since launch.
    public private(set) var appearedAt: Date?
    /// Window activation this soon after the first appearance is the launch itself.
    public static let launchGrace: TimeInterval = 3

    public init() {}

    /// An inbox view appeared (restored at launch, or opened later).
    public mutating func appeared(at date: Date = Date()) {
        if appearedAt == nil { appearedAt = date }
    }

    /// The owner showed, scrolled, clicked or wrote in the inbox.
    public mutating func ownerActed() { armed = true }

    /// The window became active: counts once the launch grace after the first appearance passed.
    public mutating func activated(at date: Date = Date()) {
        guard let appearedAt, date.timeIntervalSince(appearedAt) >= Self.launchGrace else { return }
        armed = true
    }

    /// The timeline is at its end, on screen, in an active window, and the owner has acted.
    public func allowsSeen(visible: Bool, atBottom: Bool, active: Bool) -> Bool {
        armed && visible && atBottom && active
    }
}
