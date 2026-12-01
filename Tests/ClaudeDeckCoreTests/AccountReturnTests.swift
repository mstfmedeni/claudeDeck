import ClaudeDeckCore
import Foundation
import Testing

/// Sessions going back to the account they belong on once it has room again.
@Suite struct AccountReturnTests {
    let now = Date()
    let order = ["default", "apple"]

    func usage(_ five: Double, _ week: Double = 10) -> ClaudeUsage {
        ClaudeUsage(fiveHour: UsageWindow(usedPercent: five, resetsAt: nil), sevenDay: UsageWindow(usedPercent: week, resetsAt: nil), fetchedAt: now)
    }

    func standings(default five: Double?, limited: Bool = false, apple: Double = 5) -> [String: AccountStanding] {
        ["default": AccountStanding(id: "default", usage: five.map { usage($0) },
                                    limitedUntil: limited ? now.addingTimeInterval(600) : nil),
         "apple": AccountStanding(id: "apple", usage: usage(apple))]
    }

    @Test func goesBackToTheFirstAccountWithRoom() {
        #expect(AccountPolicy.returnTarget(current: "apple", choice: nil, order: order, standings: standings(default: 4),
                                           threshold: 90, now: now) == "default")
        // Already on the first one.
        #expect(AccountPolicy.returnTarget(current: "default", choice: nil, order: order, standings: standings(default: 4),
                                           threshold: 90, now: now) == nil)
    }

    @Test func staysWhileTheHigherOneIsLimitedNearOrUnknown() {
        #expect(AccountPolicy.returnTarget(current: "apple", choice: nil, order: order, standings: standings(default: 4, limited: true),
                                           threshold: 90, now: now) == nil)
        // Hysteresis: 87 % is below the threshold but not clearly (90 - 5).
        #expect(AccountPolicy.returnTarget(current: "apple", choice: nil, order: order, standings: standings(default: 87),
                                           threshold: 90, now: now) == nil)
        #expect(AccountPolicy.returnTarget(current: "apple", choice: nil, order: order, standings: standings(default: nil),
                                           threshold: 90, now: now) == nil)
    }

    @Test func anAccountAskedForWins() {
        // Asked for apple: stays there although default has room.
        #expect(AccountPolicy.returnTarget(current: "apple", choice: "apple", order: order, standings: standings(default: 4),
                                           threshold: 90, now: now) == nil)
        // Asked for apple, moved to default at apple's limit: back to apple once it has room.
        #expect(AccountPolicy.returnTarget(current: "default", choice: "apple", order: order, standings: standings(default: 4),
                                           threshold: 90, now: now) == "apple")
        #expect(AccountPolicy.returnTarget(current: "default", choice: "apple", order: order, standings: standings(default: 4, apple: 99),
                                           threshold: 90, now: now) == nil)
    }

    func decide(_ facts: AccountPolicy.SessionFacts, running: Bool = true, auto: Bool = true) -> AccountPolicy.ReturnDecision {
        AccountPolicy.decideReturn(facts, choice: nil, running: running, autoSwitch: auto, order: order,
                                   standings: standings(default: 4), threshold: 90, now: now)
    }

    @Test func decisions() {
        #expect(decide(.init(account: "apple")) == .move(to: "default"))
        #expect(decide(.init(account: "default")) == .home)
        #expect(decide(.init(account: "apple"), running: false) == .stay(to: "default", .nextStart))
        #expect(decide(.init(account: "apple", pinned: true)) == .stay(to: "default", .pinned))
        #expect(decide(.init(account: "apple"), auto: false) == .stay(to: "default", .switchingOff))
        #expect(decide(.init(account: "apple", working: true)) == .stay(to: "default", .working))
        #expect(decide(.init(account: "apple", blocked: true)) == .stay(to: "default", .blocked))
        #expect(decide(.init(account: "apple", backgroundTasks: true)) == .stay(to: "default", .backgroundTasks))
        let moved = now.addingTimeInterval(-60)
        #expect(decide(.init(account: "apple", lastMovedAt: moved))
            == .stay(to: "default", .cooldown(until: moved.addingTimeInterval(AccountPolicy.moveCooldown))))
    }

    @Test func listShowsWhy() {
        let away = [SessionCLIAwaySession(id: UUID(), name: "Wakeroo", account: "apple", belongsOn: "default", running: false,
                                          decision: .stay(to: "default", .nextStart))]
        let text = ClaudeAccounts.awayText(away, now: now)
        #expect(text.contains("1 stopped on apple → default"))
        let idle = SessionCLIAwaySession(id: UUID(), name: "chartAI", account: "apple", belongsOn: "default", running: true,
                                         decision: .move(to: "default"))
        #expect(ClaudeAccounts.awayText([idle], now: now).contains("chartAI"))
        #expect(ClaudeAccounts.awayText([], now: now).isEmpty)
    }

    @Test func tombstoneKeepsTheChoice() {
        var session = DeckSession(projectID: UUID(), name: "s", claudeSessionID: "abc")
        session.accountChoice = "apple"
        #expect(SessionTombstone(session)?.restored().accountChoice == "apple")
    }
}
