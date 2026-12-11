import ClaudeDeckCore
import Foundation
import Testing

/// The main account kept for the reserved projects (AppFactory) past its reserve.
@Suite struct AccountReserveTests {
    let now = Date()
    let order = ["default", "apple"]
    let reserve = AccountReserve() // default account, 90 %, AppFactory

    func usage(_ five: Double, _ week: Double = 10) -> ClaudeUsage {
        ClaudeUsage(fiveHour: UsageWindow(usedPercent: five, resetsAt: nil), sevenDay: UsageWindow(usedPercent: week, resetsAt: nil), fetchedAt: now)
    }

    func standings(main five: Double, week: Double = 10, apple: Double = 20, appleLimited: Bool = false) -> [String: AccountStanding] {
        ["default": AccountStanding(id: "default", usage: usage(five, week)),
         "apple": AccountStanding(id: "apple", usage: usage(apple), limitedUntil: appleLimited ? now.addingTimeInterval(600) : nil)]
    }

    @Test func defaults() throws {
        #expect(reserve.mainAccount == ClaudeAccounts.defaultID)
        #expect(reserve.percent == 90)
        #expect(reserve.projects == ["AppFactory"])
        // An old deck.json (no key, or a partial one) loads with the defaults.
        let partial = try JSONDecoder().decode(AccountReserve.self, from: Data(#"{"percent":0}"#.utf8))
        #expect(partial == AccountReserve(percent: 0))
        let settings = try JSONDecoder().decode(DeckSettings.self, from: Data("{}".utf8))
        #expect(settings.accountReserve == AccountReserve())
    }

    @Test func reservedProjectsMatchCaseInsensitively() {
        #expect(reserve.isReserved(project: "AppFactory"))
        #expect(reserve.isReserved(project: "appfactory"))
        #expect(reserve.isReserved(project: " APPFACTORY "))
        #expect(!reserve.isReserved(project: "Pappola"))
        #expect(!reserve.isReserved(project: nil))
        #expect(AccountReserve.parseProjects(" AppFactory, Pappola ,,appfactory") == ["AppFactory", "Pappola"])
    }

    @Test func aReservedProjectIsNeverMovedOffTheMainAccount() {
        #expect(!reserve.mayMoveAutomatically(project: "AppFactory", from: "default"))
        #expect(!reserve.mayMoveAutomatically(project: "appFactory", from: "default"))
        // Off another account (to come back) is fine; other projects move freely.
        #expect(reserve.mayMoveAutomatically(project: "AppFactory", from: "apple"))
        #expect(reserve.mayMoveAutomatically(project: "Pappola", from: "default"))
    }

    @Test func roomOnTheMainAccountForOtherProjects() {
        // Below the reserve on both windows: room.
        #expect(reserve.view(standings(main: 50, week: 60), project: "Pappola")["default"]!.hasRoom(threshold: 95, now: now))
        // The 5-hour window past it: no room.
        #expect(!reserve.view(standings(main: 91), project: "Pappola")["default"]!.hasRoom(threshold: 95, now: now))
        // The weekly window past it: no room.
        #expect(!reserve.view(standings(main: 10, week: 92), project: "Pappola")["default"]!.hasRoom(threshold: 95, now: now))
        // AppFactory still sees room.
        #expect(reserve.view(standings(main: 91, week: 92), project: "AppFactory")["default"]!.hasRoom(threshold: 95, now: now))
        // Off (0): room as before.
        #expect(AccountReserve(percent: 0).view(standings(main: 91), project: "Pappola")["default"]!.hasRoom(threshold: 95, now: now))
        #expect(reserve.isActive(standings(main: 10, week: 92), now: now))
        #expect(!reserve.isActive(standings(main: 10, week: 80), now: now))
    }

    @Test func autoPlacementSkipsTheReservedMainAccount() {
        let past = reserve.view(standings(main: 91), project: "Pappola")
        #expect(AccountPolicy.pickForNew(order: order, standings: past, threshold: 95, now: now) == "apple")
        #expect(AccountPolicy.redirectNew(from: "default", order: order, standings: past, threshold: 95, now: now) == "apple")
        // Below the reserve, or a reserved project: the main account as before.
        #expect(AccountPolicy.pickForNew(order: order, standings: reserve.view(standings(main: 50), project: "Pappola"),
                                         threshold: 95, now: now) == "default")
        #expect(AccountPolicy.pickForNew(order: order, standings: reserve.view(standings(main: 91), project: "AppFactory"),
                                         threshold: 95, now: now) == "default")
        // No other account with room: the main account (nobody is stranded).
        let full = reserve.view(standings(main: 91, appleLimited: true), project: "Pappola")
        #expect(AccountPolicy.pickForNew(order: order, standings: full, threshold: 95, now: now) == "default")
        #expect(AccountPolicy.redirectNew(from: "default", order: order, standings: full, threshold: 95, now: now) == nil)
    }

    @Test func otherSessionsLeaveAtTheirNextMessageNeverMidTurn() {
        let past = reserve.view(standings(main: 91), project: "Pappola")
        let idle = AccountPolicy.SessionFacts(account: "default")
        #expect(AccountPolicy.decideMove(idle, trigger: .delivery, order: order, standings: past, threshold: 95, now: now) == .move(to: "apple"))
        let working = AccountPolicy.SessionFacts(account: "default", working: true)
        #expect(AccountPolicy.decideMove(working, trigger: .delivery, order: order, standings: past, threshold: 95, now: now) == .stay(.working))
        // Below the reserve: stays.
        let below = reserve.view(standings(main: 80), project: "Pappola")
        #expect(AccountPolicy.decideMove(idle, trigger: .delivery, order: order, standings: below, threshold: 95, now: now) == .stay(.accountHasRoom))
        // No other account with room: stays.
        let full = reserve.view(standings(main: 91, appleLimited: true), project: "Pappola")
        guard case .stay(.noRoom) = AccountPolicy.decideMove(idle, trigger: .delivery, order: order, standings: full, threshold: 95, now: now) else {
            Issue.record("expected noRoom"); return
        }
        // A session moved away doesn't go back to the reserved main account.
        #expect(AccountPolicy.returnTarget(current: "apple", choice: "default", order: order, standings: past, threshold: 95, now: now) == nil)
    }

    @Test func cliPercent() {
        #expect(SessionCLIAccountReserve.parsePercent("off") == 0)
        #expect(SessionCLIAccountReserve.parsePercent("85") == 85)
        #expect(SessionCLIAccountReserve.parsePercent("101") == nil)
        #expect(SessionCLIAccountReserve.parsePercent("x") == nil)
        #expect(SessionCLIAccountReserve(reserve, reserved: true).text == "Reserve: main default, at 90%, projects AppFactory (reserved now: other sessions leave it)")
    }
}
