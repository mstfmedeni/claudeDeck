import Foundation

// The owner inbox: messages sessions leave for the owner (`claudedeck inbox post`, `notify`,
// `ask`), the owner's own messages to a session, and the answers sessions give to them, kept as
// one conversation. The owner answers a message by reference and the answer reaches the posting
// session as a user turn (`[Owner reply to m_… "Title"]`). Contract: docs/agents.md.
// No SessionCLI references here: the phone will build this file too.

/// One thread entry under a message: the owner's reply, or the session's answer to it.
public struct InboxReply: Codable, Sendable, Equatable, Identifiable {
    public enum Author: String, Codable, Sendable {
        case owner, session
    }

    /// `r_` and 10 hex digits.
    public var id: String
    public var at: Date
    public var from: Author
    public var text: String
    /// The owner's replies: `queued` (in the session's prompt queue), `delivered` (typed in),
    /// `resumed` / `resume_queued` (a stopped session resumes with it), `no_session` (only kept).
    public var delivery: String?
    /// The session's answers: the owner reply (or `nil`: the message itself) it answers.
    public var answers: String?

    public init(id: String = OwnerInbox.newReplyID(), at: Date = Date(), from: Author, text: String, delivery: String? = nil, answers: String? = nil) {
        self.id = id
        self.at = at
        self.from = from
        self.text = text
        self.delivery = delivery
        self.answers = answers
    }

    private enum CodingKeys: String, CodingKey { case id, at, from, text, delivery, answers }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(at, forKey: .at)
        try c.encode(from, forKey: .from)
        try c.encode(text, forKey: .text)
        try c.encode(delivery, forKey: .delivery)
        try c.encode(answers, forKey: .answers)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? OwnerInbox.newReplyID()
        at = (try? c.decodeIfPresent(Date.self, forKey: .at)) ?? Date(timeIntervalSince1970: 0)
        from = (try? c.decodeIfPresent(Author.self, forKey: .from)) ?? .owner
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        delivery = try? c.decodeIfPresent(String.self, forKey: .delivery)
        answers = try? c.decodeIfPresent(String.self, forKey: .answers)
    }
}

/// One item of the inbox.
public struct InboxMessage: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// `claudedeck inbox post`.
        case post
        /// `claudedeck notify` (never needs action).
        case notify
        /// `claudedeck ask` without an agent (needs action; the note beside the session too).
        case ask
        /// The owner wrote it to a session (New message): the session is the target.
        case owner
        /// A session with "Mirror replies to Owner Inbox" on answered a turn the owner typed.
        case mirror
    }

    /// `m_` and 10 lowercase hex digits.
    public var id: String
    public var createdAt: Date
    public var kind: Kind
    /// The posting session (the target for `owner`); names kept, the message outlives both.
    public var sessionID: UUID?
    public var session: String
    public var projectID: UUID?
    public var project: String
    public var title: String
    /// Markdown.
    public var body: String
    public var needsAction: Bool
    /// What it refers to: a decision (`d_…`) or another message (`m_…`).
    public var ref: String?
    public var read: Bool
    public var done: Bool
    public var doneAt: Date?
    /// `ask`: the note beside the session that carries the same question.
    public var noteID: UUID?
    /// `owner`: what became of the text sent to the session (as `InboxReply.delivery`).
    public var delivery: String?
    /// The thread, oldest first: the owner's replies and the session's answers.
    public var replies: [InboxReply]

    public init(id: String, kind: Kind, sessionID: UUID?, session: String, projectID: UUID?, project: String,
                title: String, body: String, needsAction: Bool, ref: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.sessionID = sessionID
        self.session = session
        self.projectID = projectID
        self.project = project
        self.title = title
        self.body = body
        self.needsAction = needsAction
        self.ref = ref
        self.createdAt = createdAt
        read = kind == .owner
        done = false
        replies = []
    }

    /// The owner wrote it (shown on the right).
    public var isFromOwner: Bool { kind == .owner }
    /// The newest moment in it: its last thread entry, else when it came.
    public var updatedAt: Date { replies.last?.at ?? createdAt }
    /// Waiting on the owner: needs action and not done.
    public var isOpen: Bool { needsAction && !done }

    /// How long after a decision or approval a session's needs-action post without `--ref` still
    /// counts as being about it (`settledBy`).
    public static let settleWindow: TimeInterval = 10 * 60

    /// The open needs-action posts a settled decision or approval (`item`, asked by `session` at
    /// `createdAt`) closes: the ones with `--ref item`, and the asking session's ones without a
    /// ref posted from a minute before it to `settleWindow` after (an agent asks, then writes
    /// "approve it" in the inbox, usually without linking the two).
    public static func settledBy(_ item: String, session: UUID?, createdAt: Date, in messages: [InboxMessage]) -> [String] {
        messages.filter { message in
            guard message.isOpen else { return false }
            if message.ref == item { return true }
            guard message.ref == nil, let session, message.sessionID == session else { return false }
            let after = message.createdAt.timeIntervalSince(createdAt)
            return after >= -60 && after <= settleWindow
        }.map(\.id)
    }

    /// "project · session", or one of them when the session is named after its project.
    public var origin: String {
        if session.isEmpty || session == project { return project }
        if project.isEmpty { return session }
        return "\(project) · \(session)"
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, kind, sessionID = "sessionId", session, projectID = "projectId", project, title, body
        case needsAction, ref, read, done, doneAt, noteID = "noteId", delivery, replies
    }

    /// Every key is always there (null when unknown), as the command's other JSON.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(kind, forKey: .kind)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encode(session, forKey: .session)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(project, forKey: .project)
        try c.encode(title, forKey: .title)
        try c.encode(body, forKey: .body)
        try c.encode(needsAction, forKey: .needsAction)
        try c.encode(ref, forKey: .ref)
        try c.encode(read, forKey: .read)
        try c.encode(done, forKey: .done)
        try c.encode(doneAt, forKey: .doneAt)
        try c.encode(noteID, forKey: .noteID)
        try c.encode(delivery, forKey: .delivery)
        try c.encode(replies, forKey: .replies)
    }

    /// Tolerant: unknown kinds read as `post`, missing keys as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .post
        sessionID = try? c.decodeIfPresent(UUID.self, forKey: .sessionID)
        session = (try? c.decodeIfPresent(String.self, forKey: .session)) ?? ""
        projectID = try? c.decodeIfPresent(UUID.self, forKey: .projectID)
        project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        needsAction = (try? c.decodeIfPresent(Bool.self, forKey: .needsAction)) ?? false
        ref = try? c.decodeIfPresent(String.self, forKey: .ref)
        read = (try? c.decodeIfPresent(Bool.self, forKey: .read)) ?? false
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        doneAt = try? c.decodeIfPresent(Date.self, forKey: .doneAt)
        noteID = try? c.decodeIfPresent(UUID.self, forKey: .noteID)
        delivery = try? c.decodeIfPresent(String.self, forKey: .delivery)
        replies = (try? c.decodeIfPresent([Lossy<InboxReply>].self, forKey: .replies))?.compactMap(\.value) ?? []
    }
}

/// The rules: ids, lengths, the text a session gets, the turn an answer is read from, and the
/// command's text output.
public enum OwnerInbox {
    public static let maxTitle = 200
    /// The body's size in UTF-8 bytes (a form-encoded post stays well under the API's 256 KB).
    public static let maxBodyBytes = 64 * 1024
    /// An owner's reply or message.
    public static let maxReply = 16_000
    /// A session's answer kept in the thread (longer is cut).
    public static let maxAnswer = 32_000
    public static let maxRef = 40
    /// Done messages older than this are dropped.
    public static let doneRetention: TimeInterval = 30 * 24 * 3600
    /// At most this many kept (the oldest done ones go first, then the oldest that need nothing).
    public static let maxMessages = 2_000
    public static let maxReplies = 200

    static func hex(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let digits = Array("0123456789abcdef")
        return String((0..<count).map { _ in digits[Int(generator.next() % 16)] })
    }

    /// `m_` and 10 random lowercase hex digits.
    public static func newID() -> String { "m_" + hex(10) }
    public static func newReplyID() -> String { "r_" + hex(10) }

    /// An id as the command sends it: `m_` and letters or digits.
    public static func isValidID(_ id: String) -> Bool {
        id.hasPrefix("m_") && id.count > 2 && id.count <= 40 && id.dropFirst(2).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public struct Posted: Equatable, Sendable {
        public var title: String
        public var body: String
        public var ref: String?
    }

    /// Checks a post. Refusal codes: `bad_request` (no title), `too_long` (title over
    /// `maxTitle` characters or body over `maxBodyBytes`), `bad_ref` (not a d_/a_/m_ id).
    public static func validate(title: String, body: String, ref: String) -> Result<Posted, InboxRefusal> {
        let title = oneLine(title)
        guard !title.isEmpty else { return .failure(.init("bad_request")) }
        guard title.count <= maxTitle else { return .failure(.init("too_long")) }
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.utf8.count <= maxBodyBytes else { return .failure(.init("too_long")) }
        let ref = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ref.isEmpty {
            guard ref.count <= maxRef, ref.hasPrefix("d_") || ref.hasPrefix("a_") || ref.hasPrefix("m_"),
                  ref.dropFirst(2).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), ref.count > 2 else {
                return .failure(.init("bad_ref"))
            }
        }
        return .success(Posted(title: title, body: body, ref: ref.isEmpty ? nil : ref))
    }

    /// Text on one line (line breaks and the spaces around them folded).
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A title from free text (the owner's new message, a mirrored answer): its first non-empty
    /// line without markdown heading marks, cut at `maxTitle`.
    public static func title(from text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var line = Substring(first)
        while line.first == "#" { line = line.dropFirst() }
        let clean = line.trimmingCharacters(in: .whitespaces)
        return clean.count > maxTitle ? String(clean.prefix(maxTitle - 1)) + "…" : clean
    }

    /// The title as it goes into the reply's first line: one line, `"` as `'`, at most 120 characters.
    static func quotedTitle(_ title: String) -> String {
        let flat = oneLine(title).replacingOccurrences(of: "\"", with: "'")
        return flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
    }

    /// What the posting session gets when the owner replies.
    public static func replyText(id: String, title: String, text: String) -> String {
        "[Owner reply to \(id) \"\(quotedTitle(title))\"]\n" + text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the posting session gets when the owner marks its needs-action message done.
    public static func doneText(id: String, title: String) -> String {
        "[Owner marked \(id) \"\(quotedTitle(title))\" done]\n"
            + "The owner handled it. Continue whatever waited on it (close the matching portfolio wait if any); no reply is needed."
    }

    /// Added to the owner's reply when it settles an open needs-action message.
    public static func replySettlesNote(id: String) -> String {
        "(The owner's reply settles \(id); it is marked done. Close the matching portfolio wait if any; answer only if his reply asks something.)"
    }

    /// What the session that added a portfolio wait gets when the owner marks it done.
    public static func waitDoneText(id: String, text: String) -> String {
        "[Owner marked \(id) done: \(quotedTitle(text))]\n"
            + "The owner handled this portfolio wait. Continue whatever waited on it; no reply is needed."
    }

    /// What the session that added a portfolio wait gets when the owner settles the message or
    /// decision it refers to (posted by another session), which closes the wait.
    public static func waitSettledText(id: String, text: String, ref: String) -> String {
        "[Owner marked \(id) done: \(quotedTitle(text))]\n"
            + "The owner settled \(ref), which this portfolio wait was about, so it is closed. "
            + "Continue whatever waited on it (`claudedeck \(ref.hasPrefix("d_") ? "decision" : "inbox") get \(ref)` for details); no reply is needed."
    }

    /// What the target session gets for the owner's new message.
    public static func ownerMessageText(id: String, text: String) -> String {
        "[Owner message \(id)]\n" + text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message id in a text `replyText` or `ownerMessageText` made (also with a pasted
    /// terminal's bracketed-paste mark in front), else nil.
    public static func messageID(inPrompt text: String) -> String? {
        var text = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("\u{1b}[200~") { text = text.dropFirst(6) }
        let prefixes = ["[Owner reply to ", "[Owner message "]
        guard let prefix = prefixes.first(where: { text.hasPrefix($0) }) else { return nil }
        let rest = text.dropFirst(prefix.count)
        let id = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        return isValidID(String(id)) ? String(id) : nil
    }

    /// An owner's reply as kept and sent: trimmed, not empty, at most `maxReply` characters.
    public static func cleanReply(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxReply else { return nil }
        return text
    }

    // MARK: Turns

    /// A finished turn read from the transcript: the prompt that started it and Claude's last text.
    public struct Turn: Equatable, Sendable {
        /// The prompt's entry id (a turn is read once).
        public var promptID: String
        public var prompt: String
        public var answer: String
    }

    /// The last turn in `entries` that has an answer: the last user prompt, and the last
    /// assistant text after it. Nil while the turn has no text yet.
    public static func lastTurn(in entries: [ChatEntry]) -> Turn? {
        guard let promptIndex = entries.lastIndex(where: { $0.kind == .user && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        let after = entries[entries.index(after: promptIndex)...]
        guard let answer = after.last(where: { $0.kind == .assistant && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return Turn(promptID: entries[promptIndex].id, prompt: entries[promptIndex].text,
                    answer: text.count > maxAnswer ? String(text.prefix(maxAnswer)) + "\n… (cut)" : text)
    }

    /// A prompt the owner typed (in the terminal, from the phone or the inbox), not one
    /// ClaudeDeck or another agent typed: those start with `[ClaudeDeck`, or match what was
    /// remembered as typed by an agent (`agentKeys`, prompts folded like `promptKey`), or are
    /// one of `systemTexts` (the continue message, the overload notice…). A heuristic.
    public static func isOwnerTurn(prompt: String, agentKeys: [String], systemTexts: [String] = []) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.hasPrefix("[ClaudeDeck"), !text.hasPrefix("<") else { return false }
        if systemTexts.contains(where: { !$0.isEmpty && text == $0.trimmingCharacters(in: .whitespacesAndNewlines) }) { return false }
        let key = promptKey(text)
        return !agentKeys.contains { !$0.isEmpty && (key.hasPrefix($0) || $0.hasPrefix(key)) }
    }

    /// A prompt folded for comparing (white space runs as one space, the first 120 characters).
    public static func promptKey(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
    }

    // MARK: The command's text

    /// `claudedeck inbox list` as text: ID, TIME, PROJECT, FLAGS, TITLE. FLAGS: `!` needs
    /// action, `*` unread, `✓` done, `↩` the owner replied.
    public static func listText(_ messages: [InboxMessage], now: Date = Date()) -> String {
        let header = ["ID", "TIME", "PROJECT", "FLAGS", "TITLE"]
        func cut(_ text: String, _ max: Int) -> String {
            let flat = oneLine(text)
            return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
        }
        let rows = messages.map { [$0.id, time($0.createdAt, now: now), cut($0.project, 20), flags($0), cut($0.title, 70)] }
        let all = [header] + rows
        let widths = (0..<(header.count - 1)).map { column in all.map { $0[column].count }.max() ?? 0 }
        return all.map { row in
            row.enumerated().map { index, cell in
                index < widths.count ? cell.padding(toLength: widths[index], withPad: " ", startingAt: 0) : cell
            }.joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    static func flags(_ message: InboxMessage) -> String {
        var out = ""
        if message.needsAction { out += "!" }
        if !message.read { out += "*" }
        if message.done { out += "✓" }
        if message.replies.contains(where: { $0.from == .owner }) { out += "↩" }
        return out.isEmpty ? "-" : out
    }

    /// "14:05" today, "Nov 28 14:05" before (the Mac's time zone, fixed format).
    static func time(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d HH:mm"
        return formatter.string(from: date)
    }

    /// `claudedeck inbox get` as text: the header lines, the body, then the thread.
    public static func text(_ message: InboxMessage) -> String {
        var lines = ["id: \(message.id)", "title: \(message.title)"]
        lines.append("from: \(message.isFromOwner ? "owner → " : "")\(message.origin)")
        lines.append("kind: \(message.kind.rawValue)")
        let iso = ISO8601DateFormatter()
        lines.append("created: \(iso.string(from: message.createdAt))")
        var state: [String] = []
        if message.needsAction { state.append("needs action") }
        state.append(message.done ? "done" : "open")
        state.append(message.read ? "read" : "unread")
        lines.append("state: " + state.joined(separator: ", "))
        if let ref = message.ref { lines.append("ref: \(ref)") }
        var out = lines.joined(separator: "\n")
        if !message.body.isEmpty { out += "\n\n" + message.body }
        for reply in message.replies {
            let who = reply.from == .owner ? "owner" : (message.session.isEmpty ? "session" : message.session)
            var head = "--- \(who) · \(iso.string(from: reply.at))"
            if let delivery = reply.delivery { head += " · \(delivery)" }
            out += "\n\n" + head + "\n" + reply.text
        }
        return out
    }
}

/// `inbox get`'s JSON: the message's own keys (as `InboxMessage` writes them) plus `followUps`,
/// the messages posted with `--ref` to it (oldest first, each with its own thread). Readers of
/// the older shape just see one more key.
public struct InboxThread: Encodable, Sendable {
    public var message: InboxMessage
    public var followUps: [InboxMessage]

    public init(message: InboxMessage, followUps: [InboxMessage]) {
        self.message = message
        self.followUps = followUps
    }

    private enum CodingKeys: String, CodingKey { case followUps }

    public func encode(to encoder: Encoder) throws {
        try message.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(followUps, forKey: .followUps)
    }
}

public extension OwnerInbox {
    /// `inbox get` as text with the follow-ups after the thread: one header line each, then
    /// their body and thread.
    static func text(_ message: InboxMessage, followUps: [InboxMessage]) -> String {
        var out = text(message)
        for followUp in followUps {
            out += "\n\n=== follow-up \(followUp.id) · \(followUp.title)"
            if followUp.needsAction { out += " · " + (followUp.done ? "done" : "needs action") }
            if !followUp.body.isEmpty { out += "\n" + followUp.body }
            for reply in followUp.replies {
                out += "\n--- \(reply.from == .owner ? "owner" : (followUp.session.isEmpty ? "session" : followUp.session))\n" + reply.text
            }
        }
        return out
    }
}

public struct InboxRefusal: Error, Equatable, Sendable {
    public var code: String
    public init(_ code: String) { self.code = code }
}

/// Every message, oldest first, the sessions that mirror their answers here, and how far the
/// owner has read. Kept in Application Support/inbox.json.
public struct InboxBook: Codable, Sendable, Equatable {
    public private(set) var messages: [InboxMessage] = []
    /// Sessions with "Mirror replies to Owner Inbox" on.
    public var mirrored: Set<UUID> = []
    /// Everything up to here was seen (the timeline was scrolled to its end while visible).
    public private(set) var seenUntil: Date = .distantPast

    public init(messages: [InboxMessage] = []) {
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey { case messages, mirrored, seenUntil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One unreadable message is skipped, never the whole list (it was: one bad entry
        // emptied the inbox, and the next save wrote that over the file).
        messages = (try? c.decodeIfPresent([Lossy<InboxMessage>].self, forKey: .messages))?.compactMap(\.value) ?? []
        mirrored = (try? c.decodeIfPresent(Set<UUID>.self, forKey: .mirrored)) ?? []
        seenUntil = (try? c.decodeIfPresent(Date.self, forKey: .seenUntil)) ?? .distantPast
    }

    public func message(_ id: String) -> InboxMessage? {
        messages.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    private func index(_ id: String) -> Int? {
        messages.firstIndex { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Messages it doesn't have yet (by id), in date order with the rest; how many were added.
    @discardableResult
    public mutating func merge(_ more: [InboxMessage]) -> Int {
        let known = Set(messages.map { $0.id.lowercased() })
        let new = more.filter { !known.contains($0.id.lowercased()) }
        guard !new.isEmpty else { return 0 }
        messages = (messages + new).sorted { $0.createdAt < $1.createdAt }
        return new.count
    }

    public mutating func add(_ message: InboxMessage, now: Date = Date()) {
        messages.append(message)
        prune(now: now)
    }

    /// `inbox list`: newest first; done ones only with `all`; `project` matches the name (any case).
    public func list(project: String? = nil, unread: Bool = false, needsAction: Bool = false, all: Bool = false) -> [InboxMessage] {
        messages.reversed().filter { message in
            (all || !message.done) && (!unread || !message.read) && (!needsAction || message.needsAction)
                && (project.map { $0.isEmpty || message.project.caseInsensitiveCompare($0) == .orderedSame } ?? true)
        }
    }

    /// Needs action, not done, not read yet: the badge.
    public var unreadOpenCount: Int { messages.reduce(0) { $0 + ($1.isOpen && !$1.read ? 1 : 0) } }
    /// Needs action and not done: the inbox badge (read or not).
    public var openCount: Int { messages.reduce(0) { $0 + ($1.isOpen ? 1 : 0) } }
    /// Information only (no action), not done, not read yet: the inbox's dot, never a number.
    public var unreadInfoCount: Int { messages.reduce(0) { $0 + (!$1.needsAction && !$1.done && !$1.read ? 1 : 0) } }

    @discardableResult
    public mutating func setDone(_ id: String, _ done: Bool, at date: Date = Date()) -> InboxMessage? {
        guard let index = index(id) else { return nil }
        messages[index].done = done
        messages[index].doneAt = done ? date : nil
        if done { messages[index].read = true }
        return messages[index]
    }

    @discardableResult
    public mutating func setRead(_ id: String, _ read: Bool) -> InboxMessage? {
        guard let index = index(id) else { return nil }
        messages[index].read = read
        return messages[index]
    }

    /// The owner saw everything up to `date`: those messages read.
    public mutating func markSeen(until date: Date) {
        guard date > seenUntil else { return }
        seenUntil = date
        for index in messages.indices where !messages[index].read && messages[index].updatedAt <= date {
            messages[index].read = true
        }
    }

    /// Adds a thread entry (the oldest go past `maxReplies`). A session's answer makes the
    /// message unread again.
    @discardableResult
    public mutating func addReply(_ id: String, _ reply: InboxReply) -> InboxMessage? {
        guard let index = index(id) else { return nil }
        messages[index].replies.append(reply)
        if messages[index].replies.count > OwnerInbox.maxReplies {
            messages[index].replies.removeFirst(messages[index].replies.count - OwnerInbox.maxReplies)
        }
        if reply.from == .session { messages[index].read = false }
        return messages[index]
    }

    /// The owner's own message (`reply` nil) or one of his replies.
    public mutating func setDelivery(_ id: String, reply: String?, _ delivery: String) {
        guard let reply else {
            if let index = index(id) { messages[index].delivery = delivery }
            return
        }
        guard let index = index(id), let r = messages[index].replies.firstIndex(where: { $0.id == reply }) else { return }
        messages[index].replies[r].delivery = delivery
    }

    /// The owner's latest reply in `id` that is still on its way (queued or resuming).
    public func pendingReply(_ id: String) -> InboxReply? {
        message(id)?.replies.last { $0.from == .owner && ["queued", "resumed", "resume_queued"].contains($0.delivery ?? "") }
    }

    /// The newest owner entry in `id` (a reply, else nil: the message itself) that no session
    /// answer follows yet.
    public func unansweredOwnerReply(_ id: String) -> InboxReply? {
        guard let message = message(id), let last = message.replies.last, last.from == .owner else { return nil }
        return last
    }

    /// Done ones older than `doneRetention` go; then, over `maxMessages`, the oldest done ones,
    /// then the oldest that need nothing.
    public mutating func prune(now: Date = Date()) {
        messages.removeAll { $0.done && now.timeIntervalSince($0.doneAt ?? $0.createdAt) > OwnerInbox.doneRetention }
        guard messages.count > OwnerInbox.maxMessages else { return }
        var excess = messages.count - OwnerInbox.maxMessages
        for pass in 0..<2 where excess > 0 {
            var drop = Set<String>()
            for message in messages where excess > 0 && (pass == 0 ? message.done : !message.isOpen) {
                drop.insert(message.id)
                excess -= 1
            }
            messages.removeAll { drop.contains($0.id) }
        }
    }
}

/// One bubble of the inbox conversation.
public enum InboxTimelineEntry: Identifiable, Equatable, Sendable {
    /// A message as it came (left: a session's; right: the owner's own).
    case message(InboxMessage)
    /// A thread entry of `message`: the owner's reply (right) or the session's answer (left).
    case reply(InboxMessage, InboxReply)
    /// A decision a session asked (`claudedeck decide`).
    case decision(OwnerDecision)

    public var id: String {
        switch self {
        case .message(let message): message.id
        case .reply(_, let reply): reply.id
        case .decision(let decision): decision.id
        }
    }

    public var date: Date {
        switch self {
        case .message(let message): message.createdAt
        case .reply(_, let reply): reply.at
        case .decision(let decision): decision.createdAt
        }
    }

    /// The project it belongs to (the filter).
    public var project: String {
        switch self {
        case .message(let message), .reply(let message, _): message.project
        case .decision(let decision): decision.project
        }
    }

    /// The owner's own (right-aligned).
    public var isOwner: Bool {
        switch self {
        case .message(let message): message.isFromOwner
        case .reply(_, let reply): reply.from == .owner
        case .decision: false
        }
    }

    /// Waiting on the owner: an open message, or a pending decision ("Next open").
    public var isOpen: Bool {
        switch self {
        case .message(let message): message.isOpen
        case .reply: false
        case .decision(let decision): decision.isPending
        }
    }
}

public enum InboxTimeline {
    /// Messages, their thread entries and decisions as one conversation, oldest first.
    /// `project`: only that project's (by name, any case). Decisions: the pending ones and those
    /// answered (or cancelled) in the last `decisionDays` days.
    public static func entries(messages: [InboxMessage], decisions: [OwnerDecision], project: String? = nil,
                               now: Date = Date(), decisionDays: Int = 7) -> [InboxTimelineEntry] {
        var out: [InboxTimelineEntry] = []
        for message in messages {
            out.append(.message(message))
            for reply in message.replies { out.append(.reply(message, reply)) }
        }
        for decision in decisions where decision.isPending || now.timeIntervalSince(decision.resolvedAt) < TimeInterval(decisionDays) * 24 * 3600 {
            out.append(.decision(decision))
        }
        if let project, !project.isEmpty {
            out.removeAll { $0.project.caseInsensitiveCompare(project) != .orderedSame }
        }
        // Stable for equal dates: a message before its own thread.
        return out.enumerated().sorted { $0.element.date == $1.element.date ? $0.offset < $1.offset : $0.element.date < $1.element.date }.map(\.element)
    }

    /// The first open entry after `current` (wrapping around), for "Next open".
    public static func nextOpen(after current: String?, in entries: [InboxTimelineEntry]) -> InboxTimelineEntry? {
        let open = entries.filter(\.isOpen)
        guard !open.isEmpty else { return nil }
        guard let current, let index = entries.firstIndex(where: { $0.id == current }) else { return open.first }
        return entries[entries.index(after: index)...].first(where: \.isOpen) ?? open.first
    }

    /// Entries newer than `seenUntil` from someone else than the owner (unread).
    public static func unreadCount(_ entries: [InboxTimelineEntry], seenUntil: Date) -> Int {
        entries.reduce(0) { $0 + (!$1.isOwner && $1.date > seenUntil ? 1 : 0) }
    }
}
