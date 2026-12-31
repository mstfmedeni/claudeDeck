import ClaudeDeckCore
import SwiftUI

/// Under a session's terminal: the messages waiting for its next turns, with edit, move up,
/// send now and remove.
struct QueueStrip: View {
    @Environment(AppModel.self) private var model
    let session: DeckSession

    @State private var confirmRemoveAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Narrow panes (a split down to ~240 pt): the hint goes first, then the buttons move
            // to a second row.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    title
                    hint
                    Spacer(minLength: 6)
                    HStack(spacing: 12) { bulkButtons }.buttonStyle(.borderless).font(.caption)
                    addButton
                }
                HStack(spacing: 6) {
                    title
                    Spacer(minLength: 6)
                    HStack(spacing: 12) { bulkButtons }.buttonStyle(.borderless).font(.caption)
                    addButton
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        title
                        Spacer(minLength: 6)
                        addButton
                    }
                    HStack(spacing: 12) { bulkButtons }.buttonStyle(.borderless).font(.caption)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        title
                        Spacer(minLength: 6)
                        addButton
                    }
                    VStack(alignment: .leading, spacing: 2) { bulkButtons }.buttonStyle(.borderless).font(.caption)
                }
            }
            ForEach(Array(session.queue.enumerated()), id: \.element.id) { index, prompt in
                HStack(spacing: 6) {
                    Text("\(index + 1).").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(prompt.text).font(.callout).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button { edit(prompt) } label: { Image(systemName: "pencil") }
                        .help("Edit")
                    if index > 0 {
                        Button { model.queueAction(session.id, prompt: prompt.id, action: .moveUp) } label: { Image(systemName: "arrow.up") }
                            .help("Move Up")
                    }
                    let blocker = model.queueSendBlocker(session.id)
                    Button { model.queueAction(session.id, prompt: prompt.id, action: .sendNow) } label: { Image(systemName: "paperplane") }
                        .disabled(blocker != nil)
                        .help(blocker ?? String(localized: "Send Now (Claude takes it in while working)"))
                    Button { model.queueAction(session.id, prompt: prompt.id, action: .remove) } label: { Image(systemName: "xmark") }
                        .help("Remove")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        // On the strip, not the button: it stays up if the queue drops below two meanwhile.
        .confirmationDialog(Text("Remove the \(session.queue.count) queued messages?"), isPresented: $confirmRemoveAll) {
            Button("Remove All", role: .destructive) { model.queueAction(session.id, prompt: UUID(), action: .removeAll) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
        .onAppear {
            // Demo screenshots only: open the Remove All question.
            if AppModel.isDemo, ProcessInfo.processInfo.environment["CLAUDEDECK_DEMO_ASK_REMOVE_QUEUE"] != nil,
               session.queue.count > 1 { confirmRemoveAll = true }
        }
    }

    private var title: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.line.first.and.arrowtriangle.forward").foregroundStyle(.secondary)
            Text("Queue · \(session.queue.count)").font(.caption.weight(.semibold)).fixedSize()
        }
    }

    private var hint: some View {
        Text("Sent one at a time, when it's your turn").font(.caption).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
    }

    private var addButton: some View {
        Button { QueueStrip.askToQueue(session.id, model: model) } label: { Image(systemName: "plus") }
            .buttonStyle(.borderless)
            .help("Queue a Message…")
    }

    /// Send All / Remove All, with two or more queued. Send All is off (and says why) while the
    /// session can't take text; Remove All asks first (no undo).
    @ViewBuilder
    private var bulkButtons: some View {
        if session.queue.count > 1 {
            let blocker = model.queueSendBlocker(session.id)
            Button("Send All") { model.queueAction(session.id, prompt: UUID(), action: .sendAll) }
                .disabled(blocker != nil)
                .help(blocker ?? String(localized: "Send every queued message now, as one message"))
                .fixedSize()
            Button("Remove All") { confirmRemoveAll = true }
                .help("Remove every queued message")
                .fixedSize()
        }
    }


    private func edit(_ prompt: QueuedPrompt) {
        if let text = TextPrompt.ask(title: String(localized: "Edit Queued Message"), placeholder: String(localized: "Message"), initial: prompt.text) {
            model.queueAction(session.id, prompt: prompt.id, action: .edit(text))
        }
    }

    /// A message for the queue (it goes in at once when it's already the user's turn).
    static func askToQueue(_ id: UUID, model: AppModel) {
        if let text = TextPrompt.ask(title: String(localized: "Queue a Message"), placeholder: String(localized: "Sent when it's your turn")) {
            model.enqueue(id, text: text)
        }
    }
}
