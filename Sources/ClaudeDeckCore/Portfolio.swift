import Foundation

// The Portfolio: one card per app project (projects in the "Apps" group, and any project with
// app data set through `claudedeck app set`): what the app is for, its stage, store state,
// version, the last period's downloads and revenue, notes, and what it waits on (the owner,
// Apple, a supplier, an agent). "Waiting on you" gathers everything that waits on the owner
// across all projects (pending decisions, open needs-action inbox posts, waits on the owner),
// oldest first, and the daily digest reminds him of what has waited longer than N days.
// Kept in Application Support/portfolio.json. Contract: docs/agents.md.
// No SessionCLI references here: the phone builds this file too.

/// Where an app stands.
public enum AppStage: String, Codable, Sendable, CaseIterable {
    /// In development (not in a store yet).
    case dev
    /// Submitted, in App Store review.
    case review
    /// Live in the store.
    case live
    /// On hold.
    case paused
    /// Stopped (removed, abandoned).
    case stopped
}

/// Who a wait waits on.
public enum WaitParty: String, Codable, Sendable, CaseIterable {
    /// The owner (counts in "Waiting on you" and the reminders).
    case owner
    /// Apple (review, a support case).
    case apple
    /// A supplier (an API provider, a designer, a client).
    case supplier
    /// An agent or session (another project's work).
    case agent
}

/// Something an app waits on.
public struct PortfolioWait: Codable, Sendable, Equatable, Identifiable {
    /// `w_` and 10 lowercase hex digits.
    public var id: String
    public var on: WaitParty
    public var text: String
    /// The decision (`d_…`) or inbox message (`m_…`) it is about: answering the decision or
    /// marking the message done closes this wait (`PortfolioBook.reconcile`).
    public var ref: String?
    /// Since when it waits (`--since`, else when it was added).
    public var since: Date
    public var createdAt: Date
    /// The session that added it (its name then).
    public var createdBy: String?
    public var done: Bool
    public var doneAt: Date?
    /// Who closed it: a session's name, `owner`, or the ref that closed it (`d_… answered`).
    public var doneBy: String?
    /// The session that added it (told when the owner marks it done).
    public var createdBySession: UUID?

    public init(id: String = Portfolio.newWaitID(), on: WaitParty, text: String, ref: String? = nil, since: Date,
                createdAt: Date = Date(), createdBy: String? = nil) {
        self.id = id
        self.on = on
        self.text = text
        self.ref = ref
        self.since = since
        self.createdAt = createdAt
        self.createdBy = createdBy
        done = false
    }

    public var isOpen: Bool { !done }

    private enum CodingKeys: String, CodingKey { case id, on, text, ref, since, createdAt, createdBy, done, doneAt, doneBy, createdBySession }

    /// Every key is always there (null when unset), like the command's other JSON.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(on, forKey: .on)
        try c.encode(text, forKey: .text)
        try c.encode(ref, forKey: .ref)
        try c.encode(since, forKey: .since)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(createdBy, forKey: .createdBy)
        try c.encode(done, forKey: .done)
        try c.encode(doneAt, forKey: .doneAt)
        try c.encode(doneBy, forKey: .doneBy)
        try c.encode(createdBySession, forKey: .createdBySession)
    }

    /// Tolerant: an unknown party reads as `agent`, missing keys as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? Portfolio.newWaitID()
        on = (try? c.decodeIfPresent(String.self, forKey: .on)).flatMap { $0.flatMap(WaitParty.init(rawValue:)) } ?? .agent
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        ref = try? c.decodeIfPresent(String.self, forKey: .ref)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        since = (try? c.decodeIfPresent(Date.self, forKey: .since)) ?? createdAt
        createdBy = try? c.decodeIfPresent(String.self, forKey: .createdBy)
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        doneAt = try? c.decodeIfPresent(Date.self, forKey: .doneAt)
        doneBy = try? c.decodeIfPresent(String.self, forKey: .doneBy)
        createdBySession = try? c.decodeIfPresent(UUID.self, forKey: .createdBySession)
    }
}

/// One app's card.
public struct PortfolioApp: Codable, Sendable, Equatable, Identifiable {
    /// The project (the card's id).
    public var projectID: UUID
    /// The project's name when last written (the card outlives a removed project's name).
    public var project: String
    /// One line: what the app does.
    public var description: String?
    /// The stage as written (`AppStage` raw value); kept raw so a newer stage isn't lost.
    public var stageRaw: String?
    /// The store's state in free text ("1.2 in review", "Rejected 2.1", "Ready for sale").
    public var store: String?
    public var version: String?
    /// Downloads in `metricsPeriod` (default: the last 28 days).
    public var downloads: Int?
    /// Revenue in `metricsPeriod`, as written ("$412", "₺1.250").
    public var revenue: String?
    /// The period the numbers cover ("28d", "Nov"); nil: the last 28 days.
    public var metricsPeriod: String?
    /// Free text, the owner's or the sessions'.
    public var notes: String
    public var notesUpdatedAt: Date?
    /// The last `app set` / note / wait change, and who made it.
    public var updatedAt: Date?
    public var updatedBy: String?
    /// Open waits and recently closed ones, oldest first.
    public var waits: [PortfolioWait]

    public var id: UUID { projectID }

    public init(projectID: UUID, project: String) {
        self.projectID = projectID
        self.project = project
        notes = ""
        waits = []
    }

    public var stage: AppStage? {
        get { stageRaw.flatMap(AppStage.init(rawValue:)) }
        set { stageRaw = newValue?.rawValue }
    }

    public var openWaits: [PortfolioWait] { waits.filter(\.isOpen) }

    /// Nothing set yet (a blank card of an "Apps" project).
    public var isBlank: Bool {
        description == nil && stageRaw == nil && store == nil && version == nil && downloads == nil && revenue == nil
            && metricsPeriod == nil && notes.isEmpty && waits.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case projectID = "projectId", project, description, stage, store, version, downloads, revenue, metricsPeriod
        case notes, notesUpdatedAt, updatedAt, updatedBy, waits
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(project, forKey: .project)
        try c.encode(description, forKey: .description)
        try c.encode(stageRaw, forKey: .stage)
        try c.encode(store, forKey: .store)
        try c.encode(version, forKey: .version)
        try c.encode(downloads, forKey: .downloads)
        try c.encode(revenue, forKey: .revenue)
        try c.encode(metricsPeriod, forKey: .metricsPeriod)
        try c.encode(notes, forKey: .notes)
        try c.encode(notesUpdatedAt, forKey: .notesUpdatedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(updatedBy, forKey: .updatedBy)
        try c.encode(waits, forKey: .waits)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try c.decode(UUID.self, forKey: .projectID)
        project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        stageRaw = try? c.decodeIfPresent(String.self, forKey: .stage)
        store = try? c.decodeIfPresent(String.self, forKey: .store)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        downloads = try? c.decodeIfPresent(Int.self, forKey: .downloads)
        revenue = try? c.decodeIfPresent(String.self, forKey: .revenue)
        metricsPeriod = try? c.decodeIfPresent(String.self, forKey: .metricsPeriod)
        notes = (try? c.decodeIfPresent(String.self, forKey: .notes)) ?? ""
        notesUpdatedAt = try? c.decodeIfPresent(Date.self, forKey: .notesUpdatedAt)
        updatedAt = try? c.decodeIfPresent(Date.self, forKey: .updatedAt)
        updatedBy = try? c.decodeIfPresent(String.self, forKey: .updatedBy)
        waits = (try? c.decodeIfPresent([Lossy<PortfolioWait>].self, forKey: .waits))?.compactMap(\.value) ?? []
    }
}

/// The daily digest of what waits on the owner (Settings).
public struct PortfolioReminderSettings: Codable, Sendable, Equatable {
    /// The digest at `hour`:`minute` each day.
    public var enabled = true
    /// Items waiting on the owner at least this many days are overdue (the digest, the badge).
    public var days = 2
    public var hour = 10
    public var minute = 0

    public init() {}

    public static let dayRange = 1...30

    private enum CodingKeys: String, CodingKey { case enabled, days, hour, minute }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PortfolioReminderSettings()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        days = min(max((try? c.decodeIfPresent(Int.self, forKey: .days)) ?? d.days, Self.dayRange.lowerBound), Self.dayRange.upperBound)
        hour = min(max((try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? d.hour, 0), 23)
        minute = min(max((try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? d.minute, 0), 59)
    }
}

/// Every app's card, the reminder settings and when the digest last went. Kept in
/// Application Support/portfolio.json.
public struct PortfolioBook: Codable, Sendable, Equatable {
    public private(set) var apps: [PortfolioApp] = []
    public var reminders = PortfolioReminderSettings()
    /// When the daily digest was last due (sent, or skipped with nothing overdue).
    public var lastDigestAt: Date?
    /// Item id (lowercased) → when its session was last asked whether it still holds.
    public var staleAsked: [String: Date] = [:]

    public init(apps: [PortfolioApp] = []) {
        self.apps = apps
    }

    private enum CodingKeys: String, CodingKey { case apps, reminders, lastDigestAt, staleAsked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = (try? c.decodeIfPresent([Lossy<PortfolioApp>].self, forKey: .apps))?.compactMap(\.value) ?? []
        reminders = (try? c.decodeIfPresent(PortfolioReminderSettings.self, forKey: .reminders)) ?? PortfolioReminderSettings()
        lastDigestAt = try? c.decodeIfPresent(Date.self, forKey: .lastDigestAt)
        staleAsked = (try? c.decodeIfPresent([String: Date].self, forKey: .staleAsked)) ?? [:]
    }

    public func app(_ projectID: UUID) -> PortfolioApp? { apps.first { $0.projectID == projectID } }

    /// The wait and its app's project.
    public func wait(_ id: String) -> (projectID: UUID, wait: PortfolioWait)? {
        for app in apps {
            if let wait = app.waits.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) { return (app.projectID, wait) }
        }
        return nil
    }

    /// Changes a project's card (made when missing); its name is refreshed.
    public mutating func update(_ projectID: UUID, name: String, by who: String?, now: Date = Date(), _ change: (inout PortfolioApp) -> Void) {
        let index: Int
        if let found = apps.firstIndex(where: { $0.projectID == projectID }) {
            index = found
        } else {
            apps.append(PortfolioApp(projectID: projectID, project: name))
            index = apps.count - 1
        }
        if !name.isEmpty { apps[index].project = name }
        change(&apps[index])
        apps[index].updatedAt = now
        apps[index].updatedBy = who
    }

    /// `app set`: only the fields given change (`PortfolioUpdate`).
    public mutating func apply(_ update: PortfolioUpdate, to projectID: UUID, name: String, by who: String?, now: Date = Date()) {
        self.update(projectID, name: name, by: who, now: now) { app in
            if let value = update.description { app.description = value }
            if let value = update.stage { app.stageRaw = value?.rawValue }
            if let value = update.store { app.store = value }
            if let value = update.version { app.version = value }
            if let value = update.downloads { app.downloads = value }
            if let value = update.revenue { app.revenue = value }
            if let value = update.metricsPeriod { app.metricsPeriod = value }
        }
    }

    /// `app note`: replaces the notes, or adds a line with `append`.
    public mutating func setNotes(_ projectID: UUID, name: String, text: String, append: Bool, by who: String?, now: Date = Date()) {
        update(projectID, name: name, by: who, now: now) { app in
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if append, !app.notes.isEmpty {
                if !text.isEmpty { app.notes += "\n" + text }
            } else {
                app.notes = text
            }
            if app.notes.count > Portfolio.maxNotes { app.notes = String(app.notes.suffix(Portfolio.maxNotes)) }
            app.notesUpdatedAt = now
        }
    }

    /// `app wait add`.
    public mutating func addWait(_ wait: PortfolioWait, to projectID: UUID, name: String, now: Date = Date()) {
        update(projectID, name: name, by: wait.createdBy, now: now) { app in
            app.waits.append(wait)
        }
        prune(now: now)
    }

    /// Closes a wait (or opens it again). Nil: no such wait.
    @discardableResult
    public mutating func setWaitDone(_ id: String, _ done: Bool, by who: String?, now: Date = Date()) -> PortfolioWait? {
        for a in apps.indices {
            guard let w = apps[a].waits.firstIndex(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else { continue }
            apps[a].waits[w].done = done
            apps[a].waits[w].doneAt = done ? now : nil
            apps[a].waits[w].doneBy = done ? who : nil
            apps[a].updatedAt = now
            apps[a].updatedBy = who
            return apps[a].waits[w]
        }
        return nil
    }

    /// Open waits whose decision was answered or cancelled, or whose inbox message is done, are
    /// closed (`doneBy`: "d_… answered"). The close is kept: reopening the message later doesn't
    /// reopen the wait, and a ref that isn't known (yet, or any more) leaves the wait open.
    /// Returns the closed waits' ids.
    @discardableResult
    public mutating func reconcile(decisions: [OwnerDecision], messages: [InboxMessage], now: Date = Date()) -> [String] {
        var closed: [String] = []
        for a in apps.indices {
            for w in apps[a].waits.indices where apps[a].waits[w].isOpen {
                guard let ref = apps[a].waits[w].ref, let reason = Portfolio.resolution(of: ref, decisions: decisions, messages: messages) else { continue }
                apps[a].waits[w].done = true
                apps[a].waits[w].doneAt = now
                apps[a].waits[w].doneBy = reason
                closed.append(apps[a].waits[w].id)
            }
        }
        return closed
    }

    /// Closed waits older than `Portfolio.doneRetention` go; an app keeps at most
    /// `Portfolio.maxWaits` (the oldest closed ones go first).
    public mutating func prune(now: Date = Date()) {
        for a in apps.indices {
            apps[a].waits.removeAll { $0.done && now.timeIntervalSince($0.doneAt ?? $0.createdAt) > Portfolio.doneRetention }
            var excess = apps[a].waits.count - Portfolio.maxWaits
            guard excess > 0 else { continue }
            var drop = Set<String>()
            for wait in apps[a].waits where excess > 0 && wait.done {
                drop.insert(wait.id)
                excess -= 1
            }
            apps[a].waits.removeAll { drop.contains($0.id) }
        }
    }

    /// Every app's open waits, oldest first; `project` and `on` filter.
    public func openWaits(project: UUID? = nil, on party: WaitParty? = nil) -> [(app: PortfolioApp, wait: PortfolioWait)] {
        apps.filter { project == nil || $0.projectID == project }
            .flatMap { app in app.waits.filter { $0.isOpen && (party == nil || $0.on == party) }.map { (app, $0) } }
            .sorted { $0.wait.since < $1.wait.since }
    }
}

/// `app set`'s fields: nil leaves a field as it is; `.some(nil)` clears it (an empty value).
public struct PortfolioUpdate: Equatable, Sendable {
    public var description: String??
    public var stage: AppStage??
    public var store: String??
    public var version: String??
    public var downloads: Int??
    public var revenue: String??
    public var metricsPeriod: String??

    public init(description: String?? = nil, stage: AppStage?? = nil, store: String?? = nil, version: String?? = nil,
                downloads: Int?? = nil, revenue: String?? = nil, metricsPeriod: String?? = nil) {
        self.description = description
        self.stage = stage
        self.store = store
        self.version = version
        self.downloads = downloads
        self.revenue = revenue
        self.metricsPeriod = metricsPeriod
    }

    public var isEmpty: Bool {
        description == nil && stage == nil && store == nil && version == nil && downloads == nil && revenue == nil && metricsPeriod == nil
    }
}

/// The rules: ids, limits, refs, ages, which projects are apps.
public enum Portfolio {
    public static let maxDescription = 300
    public static let maxStore = 80
    public static let maxVersion = 40
    public static let maxRevenue = 40
    public static let maxPeriod = 40
    public static let maxWaitText = 500
    public static let maxNotes = 8_000
    /// Waits per app (the oldest closed ones go past it).
    public static let maxWaits = 200
    /// Closed waits are kept this long.
    public static let doneRetention: TimeInterval = 30 * 24 * 3600
    /// The group whose projects are apps (any case).
    public static let appsGroup = "Apps"

    /// `w_` and 10 random lowercase hex digits.
    public static func newWaitID() -> String { "w_" + OwnerInbox.hex(10) }

    /// `w_` and letters or digits.
    public static func isValidWaitID(_ id: String) -> Bool {
        id.hasPrefix("w_") && id.count > 2 && id.count <= 40 && id.dropFirst(2).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// A decision (`d_…`) or inbox message (`m_…`) id.
    public static func isValidRef(_ ref: String) -> Bool {
        (ref.hasPrefix("d_") || ref.hasPrefix("m_")) && ref.count > 2 && ref.count <= OwnerInbox.maxRef
            && ref.dropFirst(2).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Why `ref` no longer waits ("d_… answered", "d_… cancelled", "m_… done"), nil while it
    /// still does or isn't known.
    public static func resolution(of ref: String, decisions: [OwnerDecision], messages: [InboxMessage]) -> String? {
        if ref.hasPrefix("d_") {
            guard let decision = decisions.first(where: { $0.id.caseInsensitiveCompare(ref) == .orderedSame }), !decision.isPending else { return nil }
            return "\(decision.id) \(decision.isAnswered ? "answered" : "cancelled")"
        }
        if ref.hasPrefix("m_") {
            guard let message = messages.first(where: { $0.id.caseInsensitiveCompare(ref) == .orderedSame }), message.done else { return nil }
            return "\(message.id) done"
        }
        return nil
    }

    /// `--since YYYY-MM-DD`: that day's start in `calendar`'s time zone (nil: not a date).
    public static func parseDay(_ text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components), calendar.component(.day, from: date) == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    /// Whole calendar days from `since` to `now` (0: today; never below 0).
    public static func ageDays(since: Date, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let from = calendar.startOfDay(for: since)
        let to = calendar.startOfDay(for: now)
        return max(0, calendar.dateComponents([.day], from: from, to: to).day ?? 0)
    }
}

// MARK: Waiting on the owner

/// One thing that waits on the owner: a pending decision, an open needs-action inbox message, or
/// a wait on him (a wait whose ref is a pending decision or an open message is that one item).
public struct OwnerWaitItem: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case decision, message, wait
    }

    public var kind: Kind
    /// `d_…`, `m_…` or `w_…`.
    public var id: String
    public var title: String
    public var projectID: UUID?
    public var project: String
    public var since: Date
    /// The wait folded into a decision or message item (its text is `title`).
    public var waitID: String?
    /// A plain wait's own ref (`d_…`/`m_…`) when that item isn't open on its own (a message
    /// that doesn't need action, or one another wait already folded into).
    public var waitRef: String?

    public init(kind: Kind, id: String, title: String, projectID: UUID?, project: String, since: Date, waitID: String? = nil,
                waitRef: String? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.projectID = projectID
        self.project = project
        self.since = since
        self.waitID = waitID
        self.waitRef = waitRef
    }

    /// The decision or message it links to.
    public var ref: String? { kind == .wait ? waitRef : id }
}

public enum OwnerWaiting {
    /// Everything waiting on the owner, oldest first: pending decisions, open needs-action inbox
    /// messages (read or not) and open waits on the owner, from every project (not only apps).
    /// An open wait on the owner whose ref is one of those is folded into it: one item, with the
    /// wait's text and app and the older of the two dates.
    public static func items(apps: [PortfolioApp], decisions: [OwnerDecision], messages: [InboxMessage]) -> [OwnerWaitItem] {
        var out: [OwnerWaitItem] = []
        var index: [String: Int] = [:]
        for decision in decisions where decision.isPending {
            index[decision.id.lowercased()] = out.count
            out.append(OwnerWaitItem(kind: .decision, id: decision.id, title: decision.question, projectID: decision.projectID,
                                     project: decision.project, since: decision.createdAt))
        }
        for message in messages where message.isOpen {
            index[message.id.lowercased()] = out.count
            out.append(OwnerWaitItem(kind: .message, id: message.id, title: message.title, projectID: message.projectID,
                                     project: message.project, since: message.createdAt))
        }
        for app in apps {
            for wait in app.waits where wait.isOpen && wait.on == .owner {
                if let ref = wait.ref, let at = index[ref.lowercased()], out[at].waitID == nil {
                    out[at].title = wait.text
                    out[at].projectID = app.projectID
                    out[at].project = app.project
                    out[at].since = min(out[at].since, wait.since)
                    out[at].waitID = wait.id
                    continue
                }
                out.append(OwnerWaitItem(kind: .wait, id: wait.id, title: wait.text, projectID: app.projectID, project: app.project,
                                         since: wait.since, waitRef: wait.ref))
            }
        }
        // Oldest first; equal dates by id so the order is stable.
        return out.sorted { $0.since == $1.since ? $0.id < $1.id : $0.since < $1.since }
    }

    /// Items waiting `days` days or longer (the reminders' and the badge's).
    public static func overdue(_ items: [OwnerWaitItem], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [OwnerWaitItem] {
        items.filter { Portfolio.ageDays(since: $0.since, now: now, calendar: calendar) >= days }
    }

    /// Plain waits on the owner: not tied to an open decision or needs-action message (those
    /// count in the Decisions and Inbox badges). The Portfolio badge.
    public static func plainWaits(_ items: [OwnerWaitItem]) -> [OwnerWaitItem] {
        items.filter { $0.kind == .wait }
    }

    /// Open this long, an item's session is asked whether it still holds.
    public static let staleDays = 7

    /// Items open `days` days or longer whose session wasn't asked in the last `days` days,
    /// oldest first, at most `limit`.
    public static func staleDue(_ items: [OwnerWaitItem], asked: [String: Date], days: Int = staleDays, limit: Int = 3,
                                now: Date = Date(), calendar: Calendar = .current) -> [OwnerWaitItem] {
        let window = TimeInterval(days) * 24 * 3600
        return Array(overdue(items, days: days, now: now, calendar: calendar).filter { item in
            guard let last = asked[item.id.lowercased()] else { return true }
            return now.timeIntervalSince(last) >= window
        }.prefix(limit))
    }

    /// Asked ids of items no longer open are dropped.
    public static func prunedStaleAsked(_ asked: [String: Date], items: [OwnerWaitItem]) -> [String: Date] {
        let open = Set(items.map { $0.id.lowercased() })
        return asked.filter { open.contains($0.key) }
    }

    /// The question to the session that opened them (one message for all of its items).
    public static func staleText(_ items: [OwnerWaitItem], now: Date = Date(), calendar: Calendar = .current) -> String {
        let lines = items.map { item -> String in
            let days = Portfolio.ageDays(since: item.since, now: now, calendar: calendar)
            let close = switch item.kind {
            case .decision: "claudedeck decision cancel \(item.id) --reason \"...\""
            case .message: "claudedeck inbox done \(item.id)"
            case .wait: "claudedeck app wait done \(item.id)"
            }
            return "- \(item.id) \"\(OwnerInbox.quotedTitle(item.title))\" (\(days) days): close with `\(close)`"
        }
        return "[ClaudeDeck stale check] These have waited on the owner for \(staleDays) days or more:\n"
            + lines.joined(separator: "\n")
            + "\nAre they still valid? Close the ones that are moot, done or covered by something newer; "
            + "leave the ones that still hold open. No reply is needed."
    }

    /// Per project (its name; "" for none), the most first, then by name.
    public static func countsByProject(_ items: [OwnerWaitItem]) -> [(project: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in items { counts[item.project, default: 0] += 1 }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count == $1.count ? $0.project.localizedStandardCompare($1.project) == .orderedAscending : $0.count > $1.count }
    }
}

// MARK: The daily digest

public enum PortfolioDigest {
    /// Today's digest moment (`hour`:`minute` in `calendar`'s time zone).
    public static func slot(on now: Date, settings: PortfolioReminderSettings, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: settings.hour, minute: settings.minute, second: 0, of: now) ?? now
    }

    /// The digest is due: on, past today's moment, and not done since that moment (a Mac that
    /// slept through it, or was off, catches up once).
    public static func isDue(now: Date, last: Date?, settings: PortfolioReminderSettings, calendar: Calendar = .current) -> Bool {
        guard settings.enabled else { return false }
        let today = slot(on: now, settings: settings, calendar: calendar)
        guard now >= today else { return false }
        return (last ?? .distantPast) < today
    }

    /// When to look next: today's moment if still ahead, else tomorrow's.
    public static func nextCheck(after now: Date, settings: PortfolioReminderSettings, calendar: Calendar = .current) -> Date {
        let today = slot(on: now, settings: settings, calendar: calendar)
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(24 * 3600)
    }
}

// MARK: The phone

/// `RemoteSnapshot.portfolio` (hosts with `RemoteSnapshot.Feature.portfolio`).
public struct RemotePortfolio: Codable, Sendable, Equatable {
    /// The cards, in the sidebar's order: open waits and those closed in the last week; notes cut.
    public var apps: [PortfolioApp]
    /// "Waiting on you", oldest first.
    public var owner: [OwnerWaitItem]
    /// The reminder threshold in days, and how many items are past it (the badge).
    public var overdueDays: Int
    public var overdue: Int

    public init(apps: [PortfolioApp], owner: [OwnerWaitItem], overdueDays: Int, overdue: Int) {
        self.apps = apps
        self.owner = owner
        self.overdueDays = overdueDays
        self.overdue = overdue
    }

    private enum CodingKeys: String, CodingKey { case apps, owner, overdueDays, overdue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = (try? c.decodeIfPresent([Lossy<PortfolioApp>].self, forKey: .apps))?.compactMap(\.value) ?? []
        owner = (try? c.decodeIfPresent([Lossy<OwnerWaitItem>].self, forKey: .owner))?.compactMap(\.value) ?? []
        overdueDays = (try? c.decodeIfPresent(Int.self, forKey: .overdueDays)) ?? 2
        overdue = (try? c.decodeIfPresent(Int.self, forKey: .overdue)) ?? 0
    }

    /// The phone's Portfolio badge: plain waits on the owner (decisions and inbox messages
    /// have their own badges). Works with older Macs too: it reads `owner`.
    public var waitBadge: Int { OwnerWaiting.plainWaits(owner).count }
    /// Plain waits past the threshold (the badge turns orange).
    public func waitsOverdue(now: Date = Date(), calendar: Calendar = .current) -> Int {
        OwnerWaiting.overdue(OwnerWaiting.plainWaits(owner), days: overdueDays, now: now, calendar: calendar).count
    }

    /// Notes on the wire are cut to this many characters (the Mac keeps them whole).
    public static let maxNotes = 4_000
    /// Closed waits younger than this go with the cards.
    public static let doneWindow: TimeInterval = 7 * 24 * 3600

    public static func make(cards: [PortfolioApp], owner: [OwnerWaitItem], settings: PortfolioReminderSettings,
                            now: Date = Date(), calendar: Calendar = .current) -> RemotePortfolio {
        let apps = cards.map { card -> PortfolioApp in
            var copy = card
            copy.waits = card.waits.filter { $0.isOpen || now.timeIntervalSince($0.doneAt ?? $0.createdAt) < doneWindow }
            if copy.notes.count > maxNotes { copy.notes = String(copy.notes.prefix(maxNotes)) + "…" }
            return copy
        }
        let overdue = OwnerWaiting.overdue(owner, days: settings.days, now: now, calendar: calendar).count
        return RemotePortfolio(apps: apps, owner: owner, overdueDays: settings.days, overdue: overdue)
    }
}

// MARK: Labels (the Mac and the phone)

public extension AppStage {
    var title: String {
        switch self {
        case .dev: String(localized: "In development")
        case .review: String(localized: "In review")
        case .live: String(localized: "Live in store")
        case .paused: String(localized: "On hold")
        case .stopped: String(localized: "Discontinued")
        }
    }
}

public extension WaitParty {
    /// Who it waits on: "You", "Apple", "Supplier", "Agent".
    var title: String {
        switch self {
        case .owner: String(localized: "You")
        case .apple: "Apple"
        case .supplier: String(localized: "Supplier")
        case .agent: String(localized: "Agent")
        }
    }
}

public extension Portfolio {
    /// "today", "for 3 days" (Turkish: "bugün", "3 gündür").
    static func ageText(since: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = ageDays(since: since, now: now, calendar: calendar)
        return days == 0 ? String(localized: "today") : String(localized: "for \(days) days")
    }

    /// "waiting since today", "waiting for 3 days" (Turkish: "bugünden beri bekliyor", "3 gündür bekliyor").
    static func waitingText(since: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = ageDays(since: since, now: now, calendar: calendar)
        return days == 0 ? String(localized: "waiting since today") : String(localized: "waiting for \(days) days")
    }

    /// "1840 downloads · $412 · last 28 days" for a card's numbers; nil when it has none.
    static func metricsText(_ app: PortfolioApp) -> String? {
        var parts: [String] = []
        if let downloads = app.downloads { parts.append(String(localized: "\(downloads) downloads")) }
        if let revenue = app.revenue { parts.append(revenue) }
        guard !parts.isEmpty else { return nil }
        parts.append(app.metricsPeriod ?? String(localized: "last 28 days"))
        return parts.joined(separator: " · ")
    }
}
