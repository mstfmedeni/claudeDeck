import Foundation

/// A prompt an agent typed into a session (`POST /v1/sessions/{id}/prompt`, or the first prompt of
/// `POST /v1/projects/{id}/sessions`): its result goes back to that agent once, as a
/// `session.prompt_done` webhook, when the turn ends or the session stops to wait for the owner.
/// One per session (a newer prompt replaces it); kept in memory only, so a restart drops it.
public struct AgentPromptWait: Sendable, Equatable {
    public var agentID: UUID
    public var agentName: String
    public var requestID: UUID
    public var since: Date
    /// Claude was seen working on it (so an idle state after it means the turn ended).
    public var sawWorking: Bool

    public init(agentID: UUID, agentName: String, requestID: UUID = UUID(), since: Date = Date(), sawWorking: Bool = false) {
        self.agentID = agentID
        self.agentName = agentName
        self.requestID = requestID
        self.since = since
        self.sawWorking = sawWorking
    }
}

public enum AgentPromptDone {
    /// Older than this: dropped without a webhook (a session that never came back).
    public static let maxAge: TimeInterval = 6 * 3600
    /// Idle or stopped without ever showing as working: taken as done (or failed) after this.
    public static let settle: TimeInterval = 90
    /// The whole webhook body stays under this many bytes.
    public static let maxBytes = 2200

    public enum State: String, Encodable, Sendable {
        case completed
        case waitingPermission = "waiting_permission"
        case waitingQuestion = "waiting_question"
        case error
    }

    /// The line put before the agent's text, so Claude knows who sent it and that the result
    /// goes back by itself.
    public static func header(agent: String) -> String {
        "[\(agent)'dan, ClaudeDeck üzerinden · sonuç ona otomatik dönecek]"
    }

    public static func prefixed(_ text: String, agent: String) -> String {
        header(agent: agent) + "\n" + text
    }

    public enum Step: Equatable, Sendable {
        case wait
        case markWorking
        case send(State)
        case drop
    }

    /// What to do with a wait, given the session's state (AppModel.stateName) and whether its
    /// process runs.
    public static func step(_ wait: AgentPromptWait, state: String, running: Bool, now: Date = Date()) -> Step {
        let age = now.timeIntervalSince(wait.since)
        if age > maxAge { return .drop }
        guard running else { return wait.sawWorking || age > settle ? .send(.error) : .wait }
        switch state {
        case "running": return wait.sawWorking ? .wait : .markWorking
        case "needsPermission": return .send(.waitingPermission)
        case "needsAnswer": return .send(.waitingQuestion)
        case "idle": return wait.sawWorking || age > settle ? .send(.completed) : .wait
        default: return .wait
        }
    }

    /// The webhook body (snake_case through AgentJSON).
    public struct Payload: Encodable, Sendable, Equatable {
        public var event = "session.prompt_done"
        public var agent: String
        public var requestId: String
        public var sessionId: String
        public var sessionName: String
        public var project: String
        public var state: State
        public var lastMessage: String
        public var diffSummary: String
        public var truncated: Bool
    }

    /// The payload, its last message (credential-looking strings masked) cut so the encoded
    /// body fits `maxBytes`.
    public static func payload(wait: AgentPromptWait, sessionID: UUID, sessionName: String, project: String,
                               state: State, lastMessage: String?, diff: String?) -> Payload {
        let message = SecretMask.mask(lastMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var payload = Payload(agent: wait.agentName, requestId: wait.requestID.uuidString, sessionId: sessionID.uuidString,
                              sessionName: String(sessionName.prefix(120)), project: String(project.prefix(120)), state: state,
                              lastMessage: "", diffSummary: diffSummary(diff), truncated: false)
        let size = { (payload: Payload) in (try? AgentJSON.encode(payload).count) ?? Int.max }
        // JSON escaping can make the text longer than its bytes: cut, measure, cut again.
        var budget = maxBytes - size(payload)
        while budget > 0 {
            payload.lastMessage = prefix(message, bytes: budget)
            payload.truncated = payload.lastMessage.count < message.count
            let over = size(payload) - maxBytes
            if over <= 0 { return payload }
            budget -= over + 8
        }
        payload.lastMessage = ""
        payload.truncated = !message.isEmpty
        return payload
    }

    /// Whole characters, at most `bytes` of UTF-8.
    static func prefix(_ text: String, bytes: Int) -> String {
        var out = ""
        var used = 0
        for character in text {
            let count = String(character).utf8.count
            if used + count > bytes { break }
            out.append(character)
            used += count
        }
        return out
    }

    /// "3 files, +40 −12: a.swift, b.swift, c.swift" from a unified diff (at most 300 characters).
    public static func diffSummary(_ diff: String?) -> String {
        guard let diff, !diff.isEmpty else { return "" }
        var files: [String] = []
        var added = 0, removed = 0
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if let path = line.split(separator: " ").last { files.append(String(path.hasPrefix("b/") ? path.dropFirst(2) : path)) }
            } else if line.hasPrefix("+"), !line.hasPrefix("+++") {
                added += 1
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                removed += 1
            }
        }
        guard !files.isEmpty else { return "" }
        let head = "\(files.count) file\(files.count == 1 ? "" : "s"), +\(added) −\(removed): "
        var summary = head + files.joined(separator: ", ")
        if summary.count > 300 { summary = String(summary.prefix(299)) + "…" }
        return summary
    }
}
