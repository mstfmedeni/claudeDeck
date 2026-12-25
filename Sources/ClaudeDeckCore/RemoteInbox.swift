import Foundation

// The Owner Inbox for a remote (the phone): the newest messages in the snapshot, older ones a
// page at a time, a whole thread on request. Long texts are cut for the wire (bodies go up to
// 64 KB and a thread up to 200 answers of 32k characters); the Mac keeps them whole.

/// A window of inbox messages, oldest first, as a remote gets them.
public struct RemoteInboxPage: Codable, Sendable, Equatable {
    public var messages: [InboxMessage]
    /// Messages (`m_…`) whose body was cut or whose thread lost its oldest entries, and thread
    /// entries (`r_…`) whose text was cut: `inboxGet` brings the whole message.
    public var cut: [String]
    /// The inbox has older messages than these (`inboxPageRequest`).
    public var hasMoreBefore: Bool

    public init(messages: [InboxMessage], cut: [String] = [], hasMoreBefore: Bool = false) {
        self.messages = messages
        self.cut = cut
        self.hasMoreBefore = hasMoreBefore
    }
}

/// `RemoteSnapshot.inbox` (hosts with `RemoteSnapshot.Feature.inbox`).
public struct RemoteInbox: Codable, Sendable, Equatable {
    /// The newest messages (by their last thread entry) and every open one.
    public var page: RemoteInboxPage
    /// Everything up to here was seen (on the Mac or a phone: the read mark is shared).
    public var seenUntil: Date
    /// Timeline entries from sessions newer than `seenUntil` (messages, answers, decisions).
    public var unread: Int
    /// Everything waiting on the owner, each item once: pending decisions, open needs-action
    /// messages and plain owner waits (the app icon; an older phone's inbox badge). Macs before
    /// 0.6.104 counted unread needs-action messages plus pending decisions.
    public var badge: Int
    /// The inbox's own badge: open needs-action messages, read or not since 0.6.104 (unread only
    /// before; decisions have their own place). Nil from a Mac before 0.6.40: use
    /// `inboxBadge(pendingDecisions:)`.
    public var openMessages: Int?
    /// Sessions with "Mirror Replies to Owner Inbox" on.
    public var mirrored: [UUID]
    /// Where a new message goes by default (the coordinator project's first Claude session, else
    /// the last one written to); nil: no Claude session.
    public var defaultTarget: UUID?
    /// Claude sessions a new message can go to (running or resumable), in the Mac's order.
    public var targets: [UUID]
    /// Messages the owner can't reply to (their session was removed or isn't Claude).
    public var noReply: [String]

    public init(page: RemoteInboxPage, seenUntil: Date, unread: Int, badge: Int, mirrored: [UUID] = [],
                defaultTarget: UUID? = nil, targets: [UUID] = [], noReply: [String] = [], openMessages: Int? = nil) {
        self.page = page
        self.seenUntil = seenUntil
        self.unread = unread
        self.badge = badge
        self.openMessages = openMessages
        self.mirrored = mirrored
        self.defaultTarget = defaultTarget
        self.targets = targets
        self.noReply = noReply
    }

    /// The inbox row's / tab's badge: `openMessages`, or from an older Mac (which counted the
    /// pending decisions in `badge`) the badge without them. Never below zero.
    public func inboxBadge(pendingDecisions: Int) -> Int {
        max(0, openMessages ?? (badge - pendingDecisions))
    }

    /// The snapshot's window: at most `limit` messages, the newest by `updatedAt`, plus every
    /// open one (so "Next open" finds them all), cut to `maxBytes` of text in all.
    public static let snapshotLimit = 40
    public static let snapshotBytes = 600_000
    /// A body or thread entry is cut to this many characters.
    public static let maxText = 3_000
    /// At most this many thread entries per message (the newest).
    public static let maxReplies = 12
    /// A page of older messages.
    public static let pageLimit = 30
    public static let pageBytes = 600_000

    /// The newest messages of `book` and the open ones, oldest first, cut for the wire.
    public static func window(_ book: InboxBook, limit: Int = snapshotLimit, maxBytes: Int = snapshotBytes) -> RemoteInboxPage {
        let byUpdate = book.messages.sorted { $0.updatedAt > $1.updatedAt }
        let newest = byUpdate.prefix(limit)
        let ids = Set(newest.map(\.id))
        let open = byUpdate.filter { $0.isOpen && !ids.contains($0.id) }
        // Open ones first in the budget: they must not drop out.
        let chosen = open + newest
        let page = cutToBudget(chosen, maxBytes: maxBytes)
        let kept = Set(page.messages.map(\.id))
        page.messages.sort { $0.createdAt < $1.createdAt }
        let hasMore = book.messages.contains { !kept.contains($0.id) }
        return RemoteInboxPage(messages: page.messages, cut: page.cut, hasMoreBefore: hasMore)
    }

    /// `inboxPageRequest`: messages last updated before `before`, the newest `limit` of them,
    /// oldest first, cut for the wire.
    public static func page(_ book: InboxBook, before: Date, limit: Int = pageLimit, maxBytes: Int = pageBytes) -> RemoteInboxPage {
        let older = book.messages.filter { $0.updatedAt < before }.sorted { $0.updatedAt > $1.updatedAt }
        let chosen = Array(older.prefix(max(1, min(limit, 100))))
        let page = cutToBudget(chosen, maxBytes: maxBytes)
        page.messages.sort { $0.createdAt < $1.createdAt }
        return RemoteInboxPage(messages: page.messages, cut: page.cut, hasMoreBefore: older.count > page.messages.count)
    }

    /// One message as `inboxGet` sends it: whole, except that it still has to fit in a frame.
    public static func whole(_ message: InboxMessage, maxBytes: Int = RemoteFrame.maxPayload / 2) -> InboxMessage {
        var copy = message
        var total = copy.body.utf8.count + copy.replies.reduce(0) { $0 + $1.text.utf8.count }
        // The oldest thread entries go first, then the body is cut.
        while total > maxBytes, !copy.replies.isEmpty {
            total -= copy.replies.removeFirst().text.utf8.count
        }
        if total > maxBytes { copy.body = String(copy.body.utf8.prefix(maxBytes)) ?? "" }
        return copy
    }

    private final class Cut {
        var messages: [InboxMessage] = []
        var cut: [String] = []
    }

    /// Each message cut (`maxText` per text, the newest `maxReplies` entries); messages are taken
    /// in order until `maxBytes` of text is used (at least one always goes).
    private static func cutToBudget(_ messages: [InboxMessage], maxBytes: Int) -> Cut {
        let out = Cut()
        var used = 0
        for message in messages {
            var copy = message
            var shortened = false
            if copy.body.count > maxText {
                copy.body = String(copy.body.prefix(maxText)) + "…"
                shortened = true
            }
            if copy.replies.count > maxReplies {
                copy.replies.removeFirst(copy.replies.count - maxReplies)
                shortened = true
            }
            for index in copy.replies.indices where copy.replies[index].text.count > maxText {
                copy.replies[index].text = String(copy.replies[index].text.prefix(maxText)) + "…"
                out.cut.append(copy.replies[index].id)
                shortened = true
            }
            let size = copy.body.utf8.count + copy.title.utf8.count + copy.replies.reduce(0) { $0 + $1.text.utf8.count } + 300
            guard used + size <= maxBytes || out.messages.isEmpty else { break }
            used += size
            if shortened { out.cut.append(copy.id) }
            out.messages.append(copy)
        }
        let kept = Set(out.messages.flatMap { [$0.id] + $0.replies.map(\.id) })
        out.cut.removeAll { !kept.contains($0) }
        return out
    }
}

public extension RemoteInboxPage {
    /// `older` and `newer` together, oldest first; a message in both is taken from `newer`.
    static func merged(_ older: [InboxMessage], _ newer: [InboxMessage]) -> [InboxMessage] {
        let newIDs = Set(newer.map(\.id))
        return (older.filter { !newIDs.contains($0.id) } + newer).sorted { $0.createdAt < $1.createdAt }
    }
}
