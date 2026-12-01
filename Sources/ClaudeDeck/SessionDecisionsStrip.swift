import ClaudeDeckCore
import SwiftUI

/// Under a session's terminal while the session waits on the owner: one slim line, "Pending
/// decision" (or how many) with the oldest question. A click opens what this session asked, in
/// the order it asked: pending decisions as the same card as Your Decisions and the inbox
/// (answering goes through the same `answerDecision`), today's answered or cancelled ones as one
/// line, its open needs-action posts with Handled. The terminal has no message timeline to put
/// them in, so they open here, right above where the owner types.
struct SessionDecisionsStrip: View {
    @Environment(AppModel.self) private var model
    @AppStorage(InboxTextSize.key, store: .windowState) private var size = InboxTextSize.standard
    let sessionID: UUID
    @State private var contentHeight: CGFloat = 0

    /// Kept in the model: the pane is rebuilt when panes change, the strip stays as it was.
    private var open: Bool {
        get { model.inboxUI.sessionAsidesOpen.contains(sessionID) }
        nonmutating set {
            if newValue { model.inboxUI.sessionAsidesOpen.insert(sessionID) } else { model.inboxUI.sessionAsidesOpen.remove(sessionID) }
        }
    }

    /// Answered or cancelled ones stay this long in the open list.
    static let recent: TimeInterval = 24 * 3600

    var body: some View {
        let pending = SessionAsides.pending(decisions: model.decisions.decisions, messages: model.inbox.messages, session: sessionID)
        let asides = SessionAsides.asides(decisions: model.decisions.decisions, messages: model.inbox.messages, session: sessionID)
            .filter { aside in
                if aside.isWaiting { return true }
                if case .decision(let decision) = aside { return Date().timeIntervalSince(decision.resolvedAt) < Self.recent }
                return false
            }
        // Stays while open after the last answer, so the answer is seen landing.
        if !pending.isEmpty || (open && !asides.isEmpty) {
            VStack(spacing: 0) {
                Divider()
                if open {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: size * 0.6) {
                                ForEach(asides) { aside in
                                    row(aside).id(aside.id)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                        }
                        .frame(height: min(max(contentHeight, 1), 420))
                        .onAppear {
                            if let id = pending.oldestID { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) } }
                        }
                    }
                    Divider()
                }
                bar(pending)
            }
            .background(.bar)
            .animation(.snappy(duration: 0.2), value: asides.map(\.id))
        }
    }

    private func bar(_ pending: PendingAsides) -> some View {
        Button {
            let next = !open
            withAnimation(.snappy(duration: 0.2)) { open = next }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "signpost.right.and.left").foregroundStyle(pending.isEmpty ? Color.secondary : Color.orange)
                Text(pending.isEmpty ? String(localized: "No pending decision") : Self.label(pending))
                    .font(.callout.weight(.semibold)).lineLimit(1).fixedSize()
                if !open, let title = pending.oldestTitle {
                    Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: open ? "chevron.down" : "chevron.up").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(pending.isEmpty ? Color.clear : Color.orange.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(open ? String(localized: "Hide") : String(localized: "Show what this session asked"))
    }

    @ViewBuilder
    private func row(_ aside: ConversationAside) -> some View {
        switch aside {
        case .decision(let decision) where decision.isPending:
            DecisionCard(decision: decision, size: size)
        case .decision(let decision):
            ResolvedDecisionLineMac(decision: decision, size: size)
        case .post(let message):
            NeedsActionLineMac(message: message, size: size)
        }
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

/// An answered or cancelled decision on one line: question → answer, or cancelled. A click
/// shows it whole.
struct ResolvedDecisionLineMac: View {
    let decision: OwnerDecision
    let size: Double
    @State private var expanded = false

    var body: some View {
        let answered = decision.isAnswered
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: answered ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(answered ? Color.green.opacity(0.8) : Color.secondary)
            Text(decision.question).foregroundStyle(.secondary).lineLimit(expanded ? nil : 1)
            Image(systemName: "arrow.right").font(.system(size: size * 0.7)).foregroundStyle(.tertiary)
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
        .font(.system(size: size * 0.95))
        .textSelection(.enabled)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } }
        .help(decision.question)
    }
}

/// A needs-action post of the session: its title (a click opens it in the inbox) and Handled.
struct NeedsActionLineMac: View {
    @Environment(AppModel.self) private var model
    let message: InboxMessage
    let size: Double

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.bubble").foregroundStyle(.orange)
            Button(message.title) { model.showOwnerInbox(scrollTo: message.id) }
                .buttonStyle(.plain)
                .lineLimit(2)
                .help("Open in the Owner Inbox")
            Spacer(minLength: 4)
            Button("Handled") { _ = model.setInboxDone(message.id, true) }
                .controlSize(.small)
        }
        .font(.system(size: size * 0.95))
    }
}
