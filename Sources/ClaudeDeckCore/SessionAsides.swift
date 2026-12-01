import Foundation

// What a session left for the owner, shown in that session's own conversation: the decisions it
// asked (`claudedeck decide`) and its `--needs-action` inbox posts. Each sits in the conversation
// at the time it was asked, between the messages around it, so the owner can answer where he
// reads instead of going to Your Decisions or the inbox. Shared by the Mac's session pane and the
// phone's conversation view.

/// A decision or needs-action post of one session, in its conversation.
public enum ConversationAside: Identifiable, Equatable, Sendable {
    case decision(OwnerDecision)
    case post(InboxMessage)

    /// The decision's (`d_…`) or the message's (`m_…`) id: also what a view scrolls to.
    public var id: String {
        switch self {
        case .decision(let decision): decision.id
        case .post(let message): message.id
        }
    }

    /// When it was asked or posted: where it goes in the conversation.
    public var date: Date {
        switch self {
        case .decision(let decision): decision.createdAt
        case .post(let message): message.createdAt
        }
    }

    /// Still waiting on the owner: a pending decision or an open post.
    public var isWaiting: Bool {
        switch self {
        case .decision(let decision): decision.isPending
        case .post(let message): message.isOpen
        }
    }
}

/// Where the asides go among the conversation's drawn entries.
public struct AsidePlacement: Equatable, Sendable {
    /// Before the first drawn entry (older than it, or nothing is drawn).
    public var leading: [ConversationAside] = []
    /// After the entry with this id, oldest first.
    public var after: [String: [ConversationAside]] = [:]

    public init(leading: [ConversationAside] = [], after: [String: [ConversationAside]] = [:]) {
        self.leading = leading
        self.after = after
    }

    public var isEmpty: Bool { leading.isEmpty && after.isEmpty }
    /// The entries something follows: a run of grouped tool calls must end there.
    public var anchors: Set<String> { Set(after.keys) }
}

/// The pending bar over a session's composer.
public struct PendingAsides: Equatable, Sendable {
    /// Pending decisions of the session.
    public var decisions: Int
    /// Open needs-action posts of the session.
    public var posts: Int
    /// The oldest waiting item (a pending decision first): what tapping the bar scrolls to.
    public var oldestID: String?
    /// Its question or title.
    public var oldestTitle: String?

    public init(decisions: Int = 0, posts: Int = 0, oldestID: String? = nil, oldestTitle: String? = nil) {
        self.decisions = decisions
        self.posts = posts
        self.oldestID = oldestID
        self.oldestTitle = oldestTitle
    }

    public var isEmpty: Bool { decisions == 0 && posts == 0 }
}

public enum SessionAsides {
    /// The session's decisions (each id once, the first copy kept: callers pass the fresher list
    /// first), oldest first.
    public static func decisions(_ all: [OwnerDecision], session: UUID) -> [OwnerDecision] {
        var seen = Set<String>()
        return all.filter { $0.sessionID == session && seen.insert($0.id).inserted }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// The session's own needs-action posts (not the owner's messages to it). Done ones are left
    /// out unless `includeDone`. Oldest first.
    public static func posts(_ messages: [InboxMessage], session: UUID, includeDone: Bool = false) -> [InboxMessage] {
        var seen = Set<String>()
        return messages.filter {
            $0.sessionID == session && $0.needsAction && !$0.isFromOwner && (includeDone || !$0.done) && seen.insert($0.id).inserted
        }
        .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Both together, oldest first.
    public static func asides(decisions all: [OwnerDecision], messages: [InboxMessage], session: UUID) -> [ConversationAside] {
        let items = decisions(all, session: session).map(ConversationAside.decision) + posts(messages, session: session).map(ConversationAside.post)
        return items.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Places `asides` among the drawn `entries` (oldest first; an entry without a date takes the
    /// previous one's). An aside goes after the last entry not newer than it, so a decision asked
    /// mid-turn shows between the steps around it. One older than every drawn entry goes on top
    /// (`leading`) when nothing earlier exists; when earlier entries aren't drawn (`hasEarlier`),
    /// only a waiting one goes on top (it must stay reachable from the pending bar) and resolved
    /// ones wait until their part of the conversation is drawn.
    public static func place(_ asides: [ConversationAside], among entries: [(id: String, date: Date?)],
                             hasEarlier: Bool = false) -> AsidePlacement {
        var placement = AsidePlacement()
        guard !asides.isEmpty else { return placement }
        // Effective dates: an undated entry is as old as the one before it.
        var dates: [Date] = []
        dates.reserveCapacity(entries.count)
        var last = Date.distantPast
        for entry in entries {
            if let date = entry.date, date > last { last = date }
            dates.append(last)
        }
        for aside in asides.sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            // The last entry not newer than the aside (dates never decrease: binary search).
            var low = 0, high = dates.count
            while low < high {
                let mid = (low + high) / 2
                if dates[mid] <= aside.date { low = mid + 1 } else { high = mid }
            }
            if low == 0 {
                if !hasEarlier || aside.isWaiting { placement.leading.append(aside) }
            } else {
                placement.after[entries[low - 1].id, default: []].append(aside)
            }
        }
        return placement
    }

    /// The pending bar's content for a session.
    public static func pending(decisions all: [OwnerDecision], messages: [InboxMessage] = [], session: UUID) -> PendingAsides {
        let decisions = decisions(all, session: session).filter(\.isPending)
        let posts = posts(messages, session: session)
        var bar = PendingAsides(decisions: decisions.count, posts: posts.count)
        if let oldest = decisions.first {
            bar.oldestID = oldest.id
            bar.oldestTitle = oldest.question
        } else if let oldest = posts.first {
            bar.oldestID = oldest.id
            bar.oldestTitle = oldest.title
        }
        return bar
    }
}
