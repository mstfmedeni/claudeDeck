import ClaudeDeckCore
import Foundation
import Testing

@Suite struct QueueWatchdogTests {
    private let rule = String(repeating: "─", count: 40)
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func rows(box: String, spinner: Bool = false) -> [String] {
        ["● Done.", spinner ? "✻ Thinking… (12s · esc to interrupt)" : "", rule, box, rule, "  ? for shortcuts"]
    }

    private func facts(state: SessionActivity? = .idle, hookAge: TimeInterval = 200, awaiting: Bool = false,
                       stuck: TimeInterval = 120, held: Bool = false, screen: QueueWatchdog.Screen = .emptyPrompt) -> QueueWatchdog.Facts {
        .init(hookState: state, hookUpdatedAt: now.addingTimeInterval(-hookAge),
              awaitingSince: awaiting ? now.addingTimeInterval(-stuck) : nil,
              lastDelivery: now.addingTimeInterval(-stuck), oldestQueuedAt: now.addingTimeInterval(-stuck - 10),
              held: held, screen: screen)
    }

    @Test func readsTheScreen() {
        #expect(QueueWatchdog.screen(lines: rows(box: "> "), typed: nil) == .emptyPrompt)
        #expect(QueueWatchdog.screen(lines: rows(box: "❯ Try \"refactor x\""), typed: nil) == .emptyPrompt)
        #expect(QueueWatchdog.screen(lines: rows(box: "> ", spinner: true), typed: nil) == .busy)
        #expect(QueueWatchdog.screen(lines: rows(box: ">  please   check the build now"), typed: "please check the build now") == .holdsTyped)
        #expect(QueueWatchdog.screen(lines: rows(box: "> something else"), typed: "please check") == .otherText)
        // A permission prompt has no box between two rules.
        #expect(QueueWatchdog.screen(lines: ["Do you want to proceed?", "❯ 1. Yes", "  2. No"], typed: nil) == .noPrompt)
    }

    @Test func waitsUntilStuckLongEnough() {
        #expect(QueueWatchdog.decide(facts(stuck: 60), now: now) == .wait)
    }

    @Test func deliversWhenIdleWithEmptyPrompt() {
        guard case .deliver = QueueWatchdog.decide(facts(awaiting: true), now: now) else { Issue.record("expected deliver"); return }
    }

    @Test func rescuesAStaleRunningHookOnlyAfterItWentSilent() {
        #expect(QueueWatchdog.decide(facts(state: .running, hookAge: 30), now: now) == .wait)
        guard case .deliver(_, let reason) = QueueWatchdog.decide(facts(state: .running, hookAge: 200), now: now) else {
            Issue.record("expected deliver"); return
        }
        #expect(reason.contains("running"))
    }

    @Test func neverTypesIntoPromptsQuestionsOrWork() {
        guard case .stuck(_, let lingering) = QueueWatchdog.decide(facts(state: .needsPermission), now: now) else {
            Issue.record("expected stuck"); return
        }
        #expect(lingering.contains("prompt box is empty"))
        guard case .stuck = QueueWatchdog.decide(facts(state: .needsAnswer, screen: .noPrompt), now: now) else {
            Issue.record("expected stuck"); return
        }
        #expect(QueueWatchdog.decide(facts(screen: .busy), now: now) == .wait)
        guard case .stuck = QueueWatchdog.decide(facts(screen: .noPrompt), now: now) else { Issue.record("expected stuck"); return }
        guard case .stuck = QueueWatchdog.decide(facts(screen: .otherText), now: now) else { Issue.record("expected stuck"); return }
        guard case .stuck = QueueWatchdog.decide(facts(held: true), now: now) else { Issue.record("expected stuck"); return }
    }

    @Test func pressesReturnForALostReturn() {
        guard case .pressReturn = QueueWatchdog.decide(facts(screen: .holdsTyped), now: now) else { Issue.record("expected Return"); return }
    }
}
