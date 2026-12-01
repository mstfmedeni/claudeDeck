import SwiftUI

// A session's own decisions (`claudedeck decide`) and needs-action inbox posts, in its
// conversation at the time they were asked (SessionAsides places them), and the pending bar over
// the composer. A pending decision is the same card as in Your Decisions and the inbox and
// answers the same way; an answered or cancelled one is a single line.

extension RemoteStore {
    /// The session's decisions (pending, recent and the week's history) and open needs-action
    /// posts, oldest first. Empty from a Mac that sends neither.
    func conversationAsides(_ sessionID: UUID) -> [ConversationAside] {
        guard decisions != nil || inbox != nil else { return [] }
        return SessionAsides.asides(decisions: inboxDecisions, messages: inbox == nil ? [] : inboxMessages, session: sessionID)
    }

    /// What the session's pending bar counts.
    func pendingAsides(_ sessionID: UUID) -> PendingAsides {
        SessionAsides.pending(decisions: decisions ?? [], messages: inbox?.page.messages ?? [], session: sessionID)
    }
}

extension View {
    /// A decision card's surface (the conversation's and the inbox's only card).
    func decisionCardChrome() -> some View {
        padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// One aside in the conversation: a pending decision's card, a resolved decision's line, or a
/// needs-action post's line with Handled.
struct ConversationAsideRow: View {
    @Environment(RemoteStore.self) private var store
    let aside: ConversationAside

    var body: some View {
        switch aside {
        case .decision(let decision) where decision.isPending:
            DecisionCardPhone(decision: decision, sending: store.inboxUI.decisionSent[decision.id]) { answer in
                store.answerDecision(decision.id, answer: answer)
            }
            .decisionCardChrome()
            .padding(.vertical, 4)
        case .decision(let decision):
            ResolvedDecisionLine(decision: decision)
        case .post(let message):
            NeedsActionLine(message: message)
        }
    }
}

/// An answered or cancelled decision: "question → answer" (or "cancelled") on one line; a tap
/// shows it whole.
struct ResolvedDecisionLine: View {
    let decision: OwnerDecision
    @State private var expanded = false

    var body: some View {
        let answered = decision.isAnswered
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: answered ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(answered ? Color.green.opacity(0.8) : Color.secondary)
            Text(decision.question).foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 1)
            Image(systemName: "arrow.right").listFont(.caption2).foregroundStyle(.tertiary)
            Group {
                if answered {
                    Text(decision.answer ?? "").fontWeight(.semibold)
                } else {
                    Text("cancelled").foregroundStyle(.secondary)
                }
            }
            .lineLimit(expanded ? nil : 1)
            .layoutPriority(1)
            Spacer(minLength: 0)
        }
        .listFont(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } }
        .accessibilityElement(children: .combine)
    }
}

/// A needs-action post of the session: its title and Handled (marks it done; it leaves the
/// conversation).
struct NeedsActionLine: View {
    @Environment(RemoteStore.self) private var store
    let message: InboxMessage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.bubble").foregroundStyle(.orange)
            Text(message.title).lineLimit(2)
            Spacer(minLength: 4)
            Button("Handled") { store.setInboxDone(message.id, true) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.connection != .connected)
        }
        .listFont(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Over the composer while the session waits on the owner: how many, the oldest's question; a
/// tap scrolls to it.
struct PendingAsidesBar: View {
    let pending: PendingAsides
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "signpost.right.and.left").foregroundStyle(.orange)
                Text(PendingAsidesBar.label(pending)).fontWeight(.semibold).lineLimit(1).fixedSize()
                if let title = pending.oldestTitle {
                    Text(title).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up").listFont(.caption2).foregroundStyle(.tertiary)
            }
            .listFont(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Scrolls to the oldest one"))
    }

    static func label(_ pending: PendingAsides) -> String {
        var parts: [String] = []
        if pending.decisions == 1 { parts.append(String(localized: "Pending decision")) }
        if pending.decisions > 1 { parts.append(String(localized: "\(pending.decisions) pending decisions")) }
        if pending.posts == 1 { parts.append(String(localized: "To do")) }
        if pending.posts > 1 { parts.append(String(localized: "\(pending.posts) to do")) }
        return parts.joined(separator: " · ")
    }
}
