import Foundation

/// A message for a Claude session that goes in when it's the user's turn (the prompt queue).
public struct QueuedPrompt: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var text: String
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }
}

/// What can be done to a queued message.
public enum QueueAction: Codable, Sendable, Equatable {
    case remove
    case edit(String)
    /// Typed in now, while Claude works (Claude Code takes it in at its next step).
    case sendNow
    case moveUp
    /// Every queued message typed in now as one message (blank lines between them); the
    /// prompt id is ignored. Hosts with `RemoteSnapshot.Feature.queueAll`.
    case sendAll
    /// The whole queue removed; the prompt id is ignored. Hosts with `Feature.queueAll`.
    case removeAll

    /// Send Now and Send All type text in; the others only change the list.
    public var sends: Bool { self == .sendNow || self == .sendAll }
}

extension [QueuedPrompt] {
    /// The queue after `action` on `id`; `sent` is the message to type in now (`sendNow`).
    public func applying(_ action: QueueAction, to id: UUID) -> (queue: [QueuedPrompt], sent: QueuedPrompt?) {
        switch action {
        case .sendAll:
            guard !isEmpty else { return (self, nil) }
            return ([], QueuedPrompt(text: map(\.text).joined(separator: "\n\n")))
        case .removeAll:
            return ([], nil)
        default:
            break
        }
        guard let index = firstIndex(where: { $0.id == id }) else { return (self, nil) }
        var queue = self
        switch action {
        case .remove:
            queue.remove(at: index)
        case .edit(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { queue.remove(at: index) } else { queue[index].text = trimmed }
        case .sendNow:
            let sent = queue.remove(at: index)
            return (queue, sent)
        case .moveUp:
            if index > 0 { queue.swapAt(index, index - 1) }
        case .sendAll, .removeAll:
            break
        }
        return (queue, nil)
    }
}

/// Why a queued message can't be typed in right now (Send All / Send Now are off with this as
/// the reason). Checked in this order: the first that holds wins.
public enum QueueSendBlock: Equatable, Sendable {
    case notRunning
    /// Just launched: Claude Code hasn't reported since, so its prompt may not take text yet.
    case starting
    case promptOnScreen
    case compacting
    /// The last text typed in is still being checked in the transcript (it may still sit in the
    /// input box: more text now would join it).
    case confirmingSend
    case movingAccount

    public static func of(running: Bool, starting: Bool, promptOnScreen: Bool, compacting: Bool, confirmingSend: Bool = false,
                          movingAccount: Bool) -> QueueSendBlock? {
        if !running { return .notRunning }
        if starting { return .starting }
        if promptOnScreen { return .promptOnScreen }
        if compacting { return .compacting }
        if confirmingSend { return .confirmingSend }
        if movingAccount { return .movingAccount }
        return nil
    }

    /// Whether `action` may change `queue` while `block` holds: removing and editing always may;
    /// Send Now / Send All never (the queue stays as it was, nothing is typed or marked delivered).
    public static func allows(_ action: QueueAction, while block: QueueSendBlock?) -> Bool {
        block == nil || !action.sends
    }
}
