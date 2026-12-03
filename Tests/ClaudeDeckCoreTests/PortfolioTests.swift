import Foundation
import Testing
@testable import ClaudeDeckCore

/// The Portfolio (Portfolio.swift, SessionCLIPortfolio.swift): the model and its store, waits that
/// close on their refs, aging, "Waiting on you", the daily digest's timing, the routes, the form
/// parsing, the text answers and the script's part.
@Suite struct PortfolioTests {
    /// Istanbul (UTC+3, no DST): ages and the digest are counted in local days.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }

    private func day(_ text: String, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        let start = Portfolio.parseDay(text, calendar: calendar)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start)!
    }

    private func decision(_ id: String, project: String = "Flore", projectID: UUID? = nil, at: Date) -> OwnerDecision {
        OwnerDecision(id: id, question: "Fiyat değişsin mi?", options: ["Evet", "Hayır"], recommended: nil, context: nil,
                      projectID: projectID, project: project, sessionID: UUID(), session: "lead", createdAt: at)
    }

    private func message(_ id: String, project: String = "Flore", needsAction: Bool = true, at: Date) -> InboxMessage {
        InboxMessage(id: id, kind: .post, sessionID: UUID(), session: "lead", projectID: UUID(), project: project,
                     title: "Mağaza metni onayı", body: "", needsAction: needsAction, createdAt: at)
    }

    // MARK: Model

    @Test func idsAndRefs() {
        let id = Portfolio.newWaitID()
        #expect(id.hasPrefix("w_") && id.count == 12 && Portfolio.isValidWaitID(id))
        #expect(!Portfolio.isValidWaitID("w_") && !Portfolio.isValidWaitID("m_abc") && !Portfolio.isValidWaitID("w_a/b"))
        #expect(Portfolio.isValidRef("d_0123456789") && Portfolio.isValidRef("m_abc"))
        #expect(!Portfolio.isValidRef("w_abc") && !Portfolio.isValidRef("d_") && !Portfolio.isValidRef("d_a b"))
    }

    @Test func setChangesOnlyGivenFields() {
        var book = PortfolioBook()
        let id = UUID()
        book.apply(PortfolioUpdate(description: "Bitki teşhisi", stage: .some(.review), version: "1.2", downloads: .some(1840)),
                   to: id, name: "Flore", by: "lead")
        book.apply(PortfolioUpdate(revenue: "$412"), to: id, name: "Flore", by: "lead")
        var app = book.app(id)!
        #expect(app.description == "Bitki teşhisi" && app.stage == .review && app.version == "1.2" && app.downloads == 1840 && app.revenue == "$412")
        #expect(app.updatedBy == "lead" && !app.isBlank)
        // `.some(nil)` clears.
        book.apply(PortfolioUpdate(version: .some(nil), downloads: .some(nil)), to: id, name: "Flore 2", by: "lead")
        app = book.app(id)!
        #expect(app.version == nil && app.downloads == nil && app.description == "Bitki teşhisi" && app.project == "Flore 2")
    }

    @Test func notesReplaceAndAppend() {
        var book = PortfolioBook()
        let id = UUID()
        book.setNotes(id, name: "A", text: "  ilk satır \n", append: false, by: "owner")
        book.setNotes(id, name: "A", text: "ikinci", append: true, by: "lead")
        #expect(book.app(id)?.notes == "ilk satır\nikinci")
        book.setNotes(id, name: "A", text: "yeni", append: false, by: "owner")
        #expect(book.app(id)?.notes == "yeni")
        book.setNotes(id, name: "A", text: String(repeating: "x", count: Portfolio.maxNotes + 10), append: false, by: "owner")
        #expect(book.app(id)?.notes.count == Portfolio.maxNotes)
    }

    @Test func codableRoundTripAndTolerance() throws {
        var book = PortfolioBook()
        let id = UUID()
        book.apply(PortfolioUpdate(stage: .some(.live)), to: id, name: "A", by: nil)
        book.addWait(PortfolioWait(on: .apple, text: "1.2 incelemesi", since: Date(timeIntervalSince1970: 1_000_000)), to: id, name: "A")
        book.reminders.days = 3
        let data = try JSONEncoder().encode(book)
        let back = try JSONDecoder().decode(PortfolioBook.self, from: data)
        #expect(back == book)
        // A newer version's stage and party and unknown keys don't break reading.
        let newer = #"{"apps":[{"projectId":"\#(id.uuidString)","stage":"sunset","future":1,"waits":[{"id":"w_1","on":"lawyer","text":"x"}]}],"reminders":{"days":99}}"#
        let read = try JSONDecoder().decode(PortfolioBook.self, from: Data(newer.utf8))
        #expect(read.apps.first?.stageRaw == "sunset" && read.apps.first?.stage == nil)
        #expect(read.apps.first?.waits.first?.on == .agent && read.reminders.days == 30 && read.reminders.hour == 10)
        #expect(try JSONDecoder().decode(PortfolioBook.self, from: Data("{}".utf8)) == PortfolioBook())
    }

    @Test func waitDoneAndPrune() {
        var book = PortfolioBook()
        let id = UUID()
        let now = day("2026-12-02")
        let wait = PortfolioWait(id: "w_aaaa", on: .supplier, text: "API anahtarı", since: now)
        book.addWait(wait, to: id, name: "A", now: now)
        #expect(book.setWaitDone("W_AAAA", true, by: "lead", now: now)?.doneBy == "lead")
        #expect(book.openWaits().isEmpty)
        #expect(book.setWaitDone("w_none", true, by: nil) == nil)
        book.prune(now: now.addingTimeInterval(Portfolio.doneRetention + 60))
        #expect(book.app(id)?.waits.isEmpty == true)
    }

    // MARK: Refs

    @Test func waitsCloseWhenTheirRefResolves() {
        var book = PortfolioBook()
        let id = UUID()
        let now = day("2026-12-02")
        book.addWait(PortfolioWait(id: "w_d", on: .owner, text: "Fiyat onayı", ref: "d_1", since: now), to: id, name: "A", now: now)
        book.addWait(PortfolioWait(id: "w_m", on: .owner, text: "Metin onayı", ref: "m_1", since: now), to: id, name: "A", now: now)
        book.addWait(PortfolioWait(id: "w_x", on: .owner, text: "Bilinmeyen", ref: "d_unknown", since: now), to: id, name: "A", now: now)
        var pending = decision("d_1", at: now)
        var open = message("m_1", at: now)
        #expect(book.reconcile(decisions: [pending], messages: [open], now: now).isEmpty)
        pending.status = .answered
        open.done = true
        let closed = book.reconcile(decisions: [pending], messages: [open], now: now)
        #expect(Set(closed) == ["w_d", "w_m"])
        #expect(book.wait("w_d")?.wait.doneBy == "d_1 answered" && book.wait("w_m")?.wait.doneBy == "m_1 done")
        // Unknown refs stay open; reopening the message doesn't reopen the wait.
        open.done = false
        #expect(book.reconcile(decisions: [pending], messages: [open], now: now).isEmpty)
        #expect(book.wait("w_x")?.wait.isOpen == true && book.wait("w_m")?.wait.isOpen == false)
        var cancelled = decision("d_2", at: now)
        cancelled.status = .cancelled
        #expect(Portfolio.resolution(of: "d_2", decisions: [cancelled], messages: []) == "d_2 cancelled")
    }

    // MARK: Aging

    @Test func agesAreLocalCalendarDays() {
        let now = day("2026-12-02", 9)
        #expect(Portfolio.ageDays(since: day("2026-12-02", 1), now: now, calendar: calendar) == 0)
        // Late yesterday is one day, whatever the hours.
        #expect(Portfolio.ageDays(since: day("2026-12-01", 23, 59), now: now, calendar: calendar) == 1)
        #expect(Portfolio.ageDays(since: day("2026-11-29"), now: now, calendar: calendar) == 3)
        #expect(Portfolio.ageDays(since: day("2026-12-05"), now: now, calendar: calendar) == 0)
        #expect(Portfolio.parseDay("2026-02-30", calendar: calendar) == nil && Portfolio.parseDay("26-1-1", calendar: calendar) == nil)
        #expect(Portfolio.parseDay("2026-11-28", calendar: calendar) == calendar.date(from: DateComponents(year: 2026, month: 11, day: 28)))
    }

    // MARK: Waiting on you

    @Test func ownerWaitingMergesAndSortsOldestFirst() {
        let flore = UUID()
        var app = PortfolioApp(projectID: flore, project: "Flore")
        // Folded into d_1 (same matter); its text and app win, the older date stays.
        app.waits.append(PortfolioWait(id: "w_1", on: .owner, text: "Fiyat artışı onayı", ref: "d_1", since: day("2026-11-25")))
        app.waits.append(PortfolioWait(id: "w_2", on: .owner, text: "Logo seçimi", since: day("2026-11-30")))
        app.waits.append(PortfolioWait(id: "w_3", on: .apple, text: "İnceleme", since: day("2026-11-20")))
        var closed = PortfolioWait(id: "w_4", on: .owner, text: "Bitti", since: day("2026-11-01"))
        closed.done = true
        app.waits.append(closed)
        let decisions = [decision("d_1", project: "Ops", at: day("2026-11-28")), {
            var answered = decision("d_9", at: day("2026-11-01"))
            answered.status = .answered
            return answered
        }()]
        let read = { var m = message("m_1", project: "Chartu", at: day("2026-11-27")); m.read = true; return m }()
        let messages = [read, message("m_2", needsAction: false, at: day("2026-11-01"))]
        let items = OwnerWaiting.items(apps: [app], decisions: decisions, messages: messages)
        #expect(items.map(\.id) == ["d_1", "m_1", "w_2"])
        #expect(items[0].kind == .decision && items[0].title == "Fiyat artışı onayı" && items[0].project == "Flore"
            && items[0].projectID == flore && items[0].waitID == "w_1" && items[0].since == day("2026-11-25"))
        #expect(items[1].ref == "m_1" && items[2].ref == nil && items[2].kind == .wait)
        let now = day("2026-12-02")
        let overdue = OwnerWaiting.overdue(items, days: 3, now: now, calendar: calendar)
        #expect(overdue.map(\.id) == ["d_1", "m_1"])
        let counts = OwnerWaiting.countsByProject(items)
        #expect(counts.map(\.project) == ["Flore", "Chartu"] && counts.map(\.count) == [2, 1])
    }

    /// A wait whose ref isn't an open item of its own (a message that doesn't need action, or a
    /// second wait on a message another one already folded into) keeps its ref, so it can be opened.
    @Test func ownerWaitKeepsItsRefWhenNotFolded() {
        var app = PortfolioApp(projectID: UUID(), project: "Quietext")
        app.waits.append(PortfolioWait(id: "w_1", on: .owner, text: "Search Ads girişi", ref: "m_1", since: day("2026-12-01")))
        app.waits.append(PortfolioWait(id: "w_2", on: .owner, text: "Search Ads (Wakeroo)", ref: "m_1", since: day("2026-12-02")))
        app.waits.append(PortfolioWait(id: "w_3", on: .owner, text: "Test kredisi", ref: "m_2", since: day("2026-12-02")))
        let messages = [message("m_1", at: day("2026-12-01")), message("m_2", needsAction: false, at: day("2026-12-01"))]
        let items = OwnerWaiting.items(apps: [app], decisions: [], messages: messages)
        #expect(items.map(\.id) == ["m_1", "w_2", "w_3"])
        #expect(items[0].waitID == "w_1" && items[1].ref == "m_1" && items[2].ref == "m_2")
    }

    // MARK: The digest

    @Test func digestIsDueOncePerDayAfterItsTime() {
        var settings = PortfolioReminderSettings()
        settings.hour = 10
        let before = day("2026-12-02", 9, 59)
        let at = day("2026-12-02", 10, 0)
        #expect(!PortfolioDigest.isDue(now: before, last: nil, settings: settings, calendar: calendar))
        #expect(PortfolioDigest.isDue(now: at, last: nil, settings: settings, calendar: calendar))
        #expect(PortfolioDigest.isDue(now: at, last: day("2026-12-01", 10, 0), settings: settings, calendar: calendar))
        #expect(!PortfolioDigest.isDue(now: day("2026-12-02", 18), last: at, settings: settings, calendar: calendar))
        // A Mac asleep at 10:00 catches up when it wakes; the next day it is due again.
        #expect(PortfolioDigest.isDue(now: day("2026-12-02", 15), last: day("2026-12-01", 10, 1), settings: settings, calendar: calendar))
        #expect(PortfolioDigest.isDue(now: day("2026-12-03", 10, 5), last: at, settings: settings, calendar: calendar))
        settings.enabled = false
        #expect(!PortfolioDigest.isDue(now: at, last: nil, settings: settings, calendar: calendar))
        settings.enabled = true
        #expect(PortfolioDigest.nextCheck(after: before, settings: settings, calendar: calendar) == at)
        #expect(PortfolioDigest.nextCheck(after: at, settings: settings, calendar: calendar) == day("2026-12-03", 10, 0))
    }

    @Test func remoteCutsNotesAndOldClosedWaits() throws {
        let now = day("2026-12-02")
        var app = PortfolioApp(projectID: UUID(), project: "A")
        app.notes = String(repeating: "n", count: RemotePortfolio.maxNotes + 5)
        app.waits.append(PortfolioWait(id: "w_open", on: .owner, text: "x", since: day("2026-11-20")))
        var recent = PortfolioWait(id: "w_recent", on: .apple, text: "y", since: now)
        recent.done = true
        recent.doneAt = day("2026-11-30")
        var old = PortfolioWait(id: "w_old", on: .apple, text: "z", since: now)
        old.done = true
        old.doneAt = day("2026-11-01")
        app.waits += [recent, old]
        let owner = OwnerWaiting.items(apps: [app], decisions: [], messages: [])
        let remote = RemotePortfolio.make(cards: [app], owner: owner, settings: PortfolioReminderSettings(), now: now, calendar: calendar)
        #expect(remote.apps[0].waits.map(\.id) == ["w_open", "w_recent"])
        #expect(remote.apps[0].notes.count == RemotePortfolio.maxNotes + 1 && remote.overdue == 1 && remote.overdueDays == 2)
        let back = try JSONDecoder().decode(RemotePortfolio.self, from: JSONEncoder().encode(remote))
        #expect(back == remote)
        // An older Mac's snapshot has no portfolio: the field is optional.
        let snapshot = RemoteSnapshot(hostName: "Mac", sessions: [])
        #expect(try JSONDecoder().decode(RemoteSnapshot.self, from: JSONEncoder().encode(snapshot)).portfolio == nil)
        #expect(RemoteSnapshot.Feature.all.contains(RemoteSnapshot.Feature.portfolio))
    }

    // MARK: Which projects are apps

    @Test func appCardsFromTheAppsGroupAndFromData() {
        let apps = ProjectGroup(name: " apps ")
        let tools = ProjectGroup(name: "Tools")
        let a = Project(path: "/p/a", groupID: apps.id)
        let b = Project(path: "/p/b", groupID: tools.id)
        let c = Project(path: "/p/c")
        var book = PortfolioBook()
        book.apply(PortfolioUpdate(stage: .some(.dev)), to: c.id, name: "old name", by: nil)
        book.apply(PortfolioUpdate(stage: .some(.dev)), to: UUID(), name: "removed", by: nil)
        let cards = Portfolio.appCards(projects: [a, b, c], groups: [apps, tools], book: book)
        #expect(cards.map(\.project) == ["a", "c"])
        #expect(cards[0].isBlank && cards[1].stage == .dev)
    }

    // MARK: Routes and parsing

    @Test func routes() {
        func route(_ method: String, _ path: String) -> SessionCLI.Match { SessionCLI.match(method: method, path: "/v1/cli" + path) }
        #expect(route("GET", "/apps") == .route(.appList))
        #expect(route("GET", "/apps/Flore%20AI") == .route(.appGet("Flore AI")))
        #expect(route("POST", "/apps/self") == .route(.appSet("self")))
        #expect(route("POST", "/apps/%2Fp%2Fa/note") == .route(.appNote("/p/a")))
        #expect(route("POST", "/apps/self/waits") == .route(.appWaitAdd("self")))
        #expect(route("GET", "/waits") == .route(.appWaitList))
        #expect(route("POST", "/waits/w_1/done") == .route(.appWaitDone("w_1")))
        #expect(route("GET", "/waits/w_1/done") == .methodNotAllowed)
        #expect(route("POST", "/apps") == .methodNotAllowed)
        #expect(route("GET", "/apps/a/b") == .notFound)
        #expect(SessionCLI.Route.appGet("x").scope == .list && SessionCLI.Route.appSet("x").scope == .decide)
        #expect(SessionCLI.Route.appWaitDone("w").scope == .decide && SessionCLI.Route.appWaitList.scope == .list)
    }

    @Test func updateForm() throws {
        let update = try SessionCLI.portfolioUpdate(["description": " Bitki\n teşhisi ", "stage": "LIVE", "downloads": "", "format": "json"]).get()
        #expect(update.description == .some("Bitki teşhisi") && update.stage == .some(.live) && update.downloads == .some(nil))
        #expect(update.store == nil && update.version == nil)
        #expect(try SessionCLI.portfolioUpdate(["store": ""]).get().store == .some(nil))
        func refused(_ form: [String: String]) -> String? {
            if case .failure(let refusal) = SessionCLI.portfolioUpdate(form) { return refusal.code }
            return nil
        }
        #expect(refused(["format": "text"]) == "nothing_to_set")
        #expect(refused(["stage": "beta"]) == "bad_stage")
        #expect(refused(["downloads": "-3"]) == "bad_downloads" && refused(["downloads": "1k"]) == "bad_downloads")
        #expect(refused(["version": String(repeating: "1", count: Portfolio.maxVersion + 1)]) == "too_long")
    }

    @Test func waitForm() throws {
        let now = day("2026-12-02")
        let wait = try SessionCLI.portfolioWait(["on": "owner", "text": "Fiyat onayı", "ref": "d_1a2b", "since": "2026-11-28"],
                                                by: "lead", now: now, calendar: calendar).get()
        #expect(wait.on == .owner && wait.text == "Fiyat onayı" && wait.ref == "d_1a2b" && wait.createdBy == "lead")
        #expect(wait.since == Portfolio.parseDay("2026-11-28", calendar: calendar) && wait.createdAt == now)
        #expect(try SessionCLI.portfolioWait(["on": "apple", "text": "x"], by: nil, now: now).get().since == now)
        func refused(_ form: [String: String]) -> String? {
            if case .failure(let refusal) = SessionCLI.portfolioWait(form, by: nil, now: now, calendar: calendar) { return refusal.code }
            return nil
        }
        #expect(refused(["on": "boss", "text": "x"]) == "bad_party")
        #expect(refused(["on": "owner", "text": "  "]) == "bad_request")
        #expect(refused(["on": "owner", "text": "x", "ref": "w_1"]) == "bad_ref")
        #expect(refused(["on": "owner", "text": "x"]) == "ref_required")
        #expect(refused(["on": "agent", "text": "x"]) == nil)
        #expect(refused(["on": "owner", "text": "x", "ref": "m_1", "since": "2026-13-01"]) == "bad_since")
        #expect(refused(["on": "owner", "text": "x", "ref": "m_1", "since": "2027-01-01"]) == "bad_since")
        #expect(refused(["on": "owner", "text": String(repeating: "x", count: Portfolio.maxWaitText + 1)]) == "too_long")
    }

    @Test func closeMatches() throws {
        let names = ["FloreAI", "Flore-API", "Chartu", "EvKontrol", "Popalike"]
        #expect(SessionCLI.closeProjectNames("flore", names: names) == ["Flore-API", "FloreAI"])
        #expect(SessionCLI.closeProjectNames("Chartuu", names: names) == ["Chartu"])
        #expect(SessionCLI.closeProjectNames("zzzz", names: names).isEmpty)
        let response = SessionCLI.unknownAppProject("Evkontol", names: names)
        #expect(response.status == 404)
        let body = try JSONSerialization.jsonObject(with: response.body) as? [String: String]
        #expect(body?["error"] == "unknown_project" && body?["message"]?.contains("did you mean: EvKontrol") == true)
        #expect(body?["message"]?.contains("/") == false && body?["message"]?.contains("\"") == false)
        // A path's slashes and quotes don't break the script's message pattern.
        let path = SessionCLI.unknownAppProject("/Users/x/\"q\"", names: names)
        let text = String(decoding: path.body, as: UTF8.self)
        #expect(!text.contains("\\/") && !text.contains("\\\""))
    }

    @Test func textAnswers() {
        let now = day("2026-12-02")
        var app = PortfolioApp(projectID: UUID(), project: "Flore")
        app.description = "Bitki teşhisi"
        app.stage = .review
        app.downloads = 1840
        app.revenue = "$412"
        app.waits.append(PortfolioWait(id: "w_1", on: .apple, text: "1.2 incelemesi", since: day("2026-11-29")))
        let list = SessionCLI.appListText([app])
        #expect(list.contains("PROJECT") && list.contains("review") && list.contains("1840") && list.contains("Bitki teşhisi"))
        let text = SessionCLI.appText(app, now: now)
        #expect(text.contains("stage: review") && text.contains("metrics (28d): 1840 downloads, revenue $412") && text.contains("w_1"))
        let waits = SessionCLI.waitListText([SessionCLIWait(projectId: app.projectID, project: "Flore", wait: app.waits[0])], now: now, calendar: calendar)
        #expect(waits.contains("w_1") && waits.contains("apple") && waits.contains("3d") && waits.contains("Flore"))
        #expect(SessionCLI.appListText([]).hasPrefix("no apps"))
        #expect(SessionCLI.waitListText([]) == "nothing waiting")
    }

    @Test func waitJSONCarriesItsApp() throws {
        let id = UUID()
        let wait = PortfolioWait(id: "w_1", on: .owner, text: "x", since: Date(timeIntervalSince1970: 0))
        let data = try JSONEncoder().encode(SessionCLIWait(projectId: id, project: "Flore", wait: wait))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["id"] as? String == "w_1" && object?["project"] as? String == "Flore" && object?["projectId"] as? String == id.uuidString)
        #expect(object?["ref"] is NSNull && object?["on"] as? String == "owner")
    }

    // MARK: The script

    private struct Run {
        var code: Int32
        var out: String
        var err: String
        var calls: [[String]]
    }

    /// `claudedeck` with a stand-in curl that logs its arguments and answers `body`/`status`.
    private func run(_ args: [String], answer: (body: String, status: String) = ("ok", "200 0"), stdin: String? = nil) throws -> Run {
        let dir = FileManager.default.temporaryDirectory.appending(path: "claudedeck-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "claudedeck")
        try Data(SessionCLI.script.utf8).write(to: script)
        try Data(answer.body.utf8).write(to: dir.appending(path: "body"))
        try Data(answer.status.utf8).write(to: dir.appending(path: "status"))
        let curl = dir.appending(path: "curl")
        try Data(#"""
        #!/bin/sh
        d=$(dirname "$0")
        for a in "$@"; do printf '%s\037' "$a"; done >> "$d/calls"
        printf '\036' >> "$d/calls"
        cat "$d/body"; printf '\n'; cat "$d/status"
        """#.utf8).write(to: curl)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path] + args
        process.environment = ["PATH": dir.path + ":/usr/bin:/bin", "HOME": dir.path, "CLAUDEDECK_CONNECT_RETRIES": "0",
                               "CLAUDEDECK_CLI_TOKEN": "tok", "CLAUDEDECK_CLI_URL": "http://127.0.0.1:1/v1/cli"]
        let out = Pipe(), err = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = input
        try process.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try input.fileHandleForWriting.close()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let raw = (try? String(contentsOf: dir.appending(path: "calls"), encoding: .utf8)) ?? ""
        let calls = raw.split(separator: "\u{1E}").map { $0.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty } }
        return Run(code: process.terminationStatus, out: String(decoding: outData, as: UTF8.self),
                   err: String(decoding: errData, as: UTF8.self), calls: calls)
    }

    @Test func scriptAppSetSendsOnlyGivenFields() throws {
        let set = try run(["app", "set", "Flore AI", "--stage", "live", "--downloads=1840", "--revenue", "", "--json"])
        #expect(set.code == 0 && set.calls.count == 1)
        let call = set.calls.first ?? []
        #expect(call.last == "http://127.0.0.1:1/v1/cli/apps/Flore%20AI")
        #expect(call.contains("stage=live") && call.contains("downloads=1840") && call.contains("revenue=") && call.contains("format=json"))
        #expect(!call.contains { $0.hasPrefix("description=") || $0.hasPrefix("store=") || $0.hasPrefix("version=") })
        #expect(try run(["app", "set", "Flore"]).code == 2)
        #expect(try run(["app", "set", "Flore", "--stage", "beta"]).code == 2)
        #expect(try run(["app", "set", "Flore", "--downloads", "12k"]).code == 2)
        #expect(try run(["app", "set", "--stage", "live"]).code == 2)
        #expect(try run(["app", "frobnicate"]).code == 2)
    }

    @Test func scriptAppNoteAndGetAndList() throws {
        let note = try run(["app", "note", "self", "-", "--append"], stdin: "- madde bir\n")
        #expect(note.code == 0 && note.calls.first?.last == "http://127.0.0.1:1/v1/cli/apps/self/note")
        #expect(note.calls.first?.contains("text=- madde bir") == true && note.calls.first?.contains("append=1") == true)
        let dashed = try run(["app", "note", "self", "--", "-x kısa"])
        #expect(dashed.code == 0 && dashed.calls.first?.contains("text=-x kısa") == true && dashed.calls.first?.contains("append=0") == true)
        #expect(try run(["app", "note", "self", "-x"]).code == 2)
        #expect(try run(["app", "note", "self"]).code == 2)
        let get = try run(["app", "get", "self"])
        #expect(get.code == 0 && get.calls.first?.last == "http://127.0.0.1:1/v1/cli/apps/self" && get.calls.first?.contains("-G") == true)
        let list = try run(["app", "list", "--json"], answer: ("[]", "200 0"))
        #expect(list.code == 0 && list.out == "[]\n" && list.calls.first?.last == "http://127.0.0.1:1/v1/cli/apps")
    }

    @Test func scriptWaits() throws {
        let add = try run(["app", "wait", "add", "self", "--on", "owner", "--text", "Fiyat onayı", "--ref", "d_1a", "--since", "2026-11-28"],
                          answer: ("w_0123456789", "200 0"))
        #expect(add.code == 0 && add.out == "w_0123456789\n")
        #expect(add.calls.first?.last == "http://127.0.0.1:1/v1/cli/apps/self/waits")
        #expect(add.calls.first?.contains("on=owner") == true && add.calls.first?.contains("ref=d_1a") == true
            && add.calls.first?.contains("since=2026-11-28") == true)
        #expect(try run(["app", "wait", "add", "self", "--text", "x"]).code == 2)
        #expect(try run(["app", "wait", "add", "self", "--on", "boss", "--text", "x"]).code == 2)
        #expect(try run(["app", "wait", "add", "self", "--on", "owner"]).code == 2)
        #expect(try run(["app", "wait", "add", "self", "--on", "owner", "--text", "x", "--ref", "w_1"]).code == 2)
        #expect(try run(["app", "wait", "add", "self", "--on", "owner", "--text", "x", "--since", "28.11.2026"]).code == 2)
        let done = try run(["app", "wait", "done", "w_0123456789"])
        #expect(done.code == 0 && done.calls.first?.last == "http://127.0.0.1:1/v1/cli/waits/w_0123456789/done")
        #expect(try run(["app", "wait", "done", "m_1"]).code == 2)
        let list = try run(["app", "wait", "list", "--on", "owner"])
        #expect(list.code == 0 && list.calls.first?.last == "http://127.0.0.1:1/v1/cli/waits" && list.calls.first?.contains("on=owner") == true)
        let refused = try run(["app", "wait", "done", "w_1"], answer: (#"{"error":"unknown_wait"}"#, "404 5"))
        #expect(refused.code == 5 && refused.err.contains("unknown_wait") && refused.err.contains("app wait list"))
        let unknown = try run(["app", "get", "Evkontol"],
                              answer: (#"{"error":"unknown_project","message":"no project matches Evkontol; did you mean: EvKontrol"}"#, "404 5"))
        #expect(unknown.code == 5 && unknown.err.contains("did you mean: EvKontrol"))
    }

    @Test func helpAndSkillMentionTheCommands() {
        #expect(SessionCLI.script.contains("claudedeck app wait add PROJECT --on owner|apple|supplier|agent --text TEXT"))
        #expect(SessionCLI.script.contains("app|apps) cmd_app"))
        #expect(SessionCLI.skill.contains("### Portfolio (app projects)"))
    }
}
