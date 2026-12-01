import Foundation

// How the Owner Inbox conversation is laid out, shared by the Mac and the phone so they read the
// same: a day separator before each new day, and one header (sender and time) for a run of
// consecutive entries from the same sender, like a messaging app.

/// One row of the laid-out conversation.
public enum InboxLayoutRow: Identifiable, Equatable, Sendable {
    /// "Today", "Yesterday" or a date: the start of `day` (in the calendar used).
    case day(Date)
    /// An entry; `header` false when it continues the previous entry's run (same sender, same
    /// day, close in time): its name and time aren't repeated.
    case entry(InboxTimelineEntry, header: Bool)

    public var id: String {
        switch self {
        case .day(let date): "day-\(Int(date.timeIntervalSince1970))"
        case .entry(let entry, _): entry.id
        }
    }
}

public enum InboxLayout {
    /// Entries this close to the previous one from the same sender share its header.
    public static let groupWindow: TimeInterval = 5 * 60

    /// Who an entry is from, for grouping: the owner, a session (by id, else by name), or a
    /// decision (never grouped: its card has its own header).
    public static func sender(_ entry: InboxTimelineEntry) -> String {
        switch entry {
        case .decision(let decision): return "decision:" + decision.id
        case .message(let message):
            return message.isFromOwner ? "owner" : sessionKey(message)
        case .reply(let message, let reply):
            return reply.from == .owner ? "owner" : sessionKey(message)
        }
    }

    private static func sessionKey(_ message: InboxMessage) -> String {
        if let id = message.sessionID { return "session:" + id.uuidString }
        return "name:" + message.project + "/" + message.session
    }

    /// The rows for `entries` (oldest first): day separators and header flags.
    public static func rows(_ entries: [InboxTimelineEntry], calendar: Calendar = .current,
                            window: TimeInterval = groupWindow) -> [InboxLayoutRow] {
        var rows: [InboxLayoutRow] = []
        var previous: InboxTimelineEntry?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            let newDay = previous.map { calendar.startOfDay(for: $0.date) != day } ?? true
            if newDay { rows.append(.day(day)) }
            var header = true
            if let previous, !newDay, sender(previous) == sender(entry), !sender(entry).hasPrefix("decision:"),
               entry.date.timeIntervalSince(previous.date) <= window {
                header = false
            }
            rows.append(.entry(entry, header: header))
            previous = entry
        }
        return rows
    }

    public enum DayName: Equatable, Sendable {
        case today, yesterday
        /// Within the last week: the weekday name.
        case weekday(Date)
        case date(Date)
    }

    /// How a day separator names `day`: Today, Yesterday, a weekday this week, else a date.
    public static func dayName(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> DayName {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: day)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        switch days {
        case 0: return .today
        case 1: return .yesterday
        case 2..<7: return .weekday(start)
        default: return .date(start)
        }
    }
}
