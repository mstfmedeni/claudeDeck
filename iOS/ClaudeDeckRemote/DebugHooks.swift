// Simulator testing only: the hooks (file-driven input, approvals, the touchpad's key log)
// are compiled out of device builds, so no App Store or TestFlight binary contains them.
#if DEBUG || targetEnvironment(simulator)
import ScreenSharingKit
import SwiftTerm
import UIKit

/// Simulator testing: with `CLAUDEDECK_DEBUG=1` in the launch environment, files dropped into
/// `tmp/debug/` drive the app and `tmp/debug/remote.txt` reports its state.
///   queuedemo.txt (working / blocked: a made-up queued session, no Mac) · agents.txt (load the Agents screen's data) · <agent-id>.agentapprove / .agentreject · <session-id>.askagent (an agent id) ·
///   fix.txt (a ServerPlan deploy id: Fix with Claude) · clear.txt ("all" or deploy ids: clear failed deploys) · <decision-id>.decide (the answer) · <approval-id>.reapprove (Approve anyway) · show.txt also takes dashboard / servers / simulators / decisions / agenda / connectionlog ·
///   agy.txt (a prompt: Antigravity in the first project) ·
///   input.txt (JSON [RemoteInput]: sent to the Mac) · inputs.txt (written: the touchpad's key and text inputs, one JSON line each) · touchpadpreview.txt (on / locked / off) · show.txt "touchpad" · track.txt (seconds: the main run loop stays in tracking mode, as while a finger is on the screen) · show.txt "inbox" · search.txt / filter.txt (the session list's search text / filter) · <m_id>.inbox (the inbox at it) · <m_id>.inboxreply (quote it) · inboxsend.txt (send the composer text) · inboxbeside.txt (iPad Both: 1/0) · show.txt "portfolio" · portfoliopush.txt (the digest's tap: Waiting on you) ·
///   homefiles.txt (a folder in the Mac's home) · addresses.txt (one per line; empty: automatic) · pair.txt (a claudedeck:// link) · screen.txt (empty: the Mac's screen; or a vnc:// URL) · relaytest.txt (ok / fail / off: Mac Screen through a test loopback relay) · <id>.open · <id>.window (new window) · <id>.mode (Shift+Tab) · <project-id>.pin (toggle) / .rename (new name) · <id>.attach (an off-screen terminal, for .type and screen-<id>.txt) · <id>.answer (JSON [QuestionAnswer]) · <id>.files (text, sent with a photo and a file) · <id>.approve / <id>.deny · <id>.type (text, "\r" = Enter)
@MainActor
final class DebugHooks {
    private let store: RemoteStore
    private let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "debug")
    private var timer: Timer?
    private var terminals: [UUID: RemoteTerminalUIView] = [:]

    static func startIfRequested(store: RemoteStore) -> DebugHooks? {
        guard ProcessInfo.processInfo.environment["CLAUDEDECK_DEBUG"] != nil else { return nil }
        let hooks = DebugHooks(store: store)
        try? FileManager.default.createDirectory(at: hooks.dir, withIntermediateDirectories: true)
        hooks.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { hooks.tick() }
        }
        // Tracking mode too: the report keeps coming while track.txt holds the run loop.
        if let timer = hooks.timer { RunLoop.main.add(timer, forMode: .common) }
        hooks.watchMainThread()
        let arrivals = hooks.dir.appending(path: "arrivals.txt")
        try? FileManager.default.removeItem(at: arrivals)
        // inputs.txt: one JSON line per key or text input (pointer motion left out), for checks
        // of what a key press sends without a Mac.
        let inputs = hooks.dir.appending(path: "inputs.txt")
        try? FileManager.default.removeItem(at: inputs)
        store.onInput = { events in
            let typed = events.filter { if case .key = $0 { return true }; if case .text = $0 { return true }; return false }
            guard !typed.isEmpty, let data = try? JSONEncoder().encode(typed) else { return }
            if !FileManager.default.fileExists(atPath: inputs.path) { FileManager.default.createFile(atPath: inputs.path, contents: nil) }
            guard let handle = try? FileHandle(forWritingTo: inputs) else { return }
            handle.seekToEndOfFile()
            handle.write(data + Data("\n".utf8))
            try? handle.close()
        }
        store.onHistoryPage = { id, page in
            // When each entry (and each filled-in result) reached the phone, for latency checks.
            let now = Date().timeIntervalSince1970
            let lines = page.entries.map { "\(now) \(id.uuidString.prefix(8)) \(page.reset ? "reset" : page.before != nil ? "older" : "newer") \($0.id) \($0.result == nil && $0.kind == .tool ? "pending" : "done") \($0.text.prefix(40).replacingOccurrences(of: "\n", with: " "))" }
                + (page.updated ?? []).map { "\(now) \(id.uuidString.prefix(8)) updated \($0.id) \($0.result == nil && $0.kind == .tool ? "pending" : "done")" }
            guard !lines.isEmpty, let handle = (try? FileHandle(forWritingTo: arrivals)) ?? {
                FileManager.default.createFile(atPath: arrivals.path, contents: nil)
                return try? FileHandle(forWritingTo: arrivals)
            }() else { return }
            handle.seekToEndOfFile()
            handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            try? handle.close()
        }
        return hooks
    }

    private init(store: RemoteStore) { self.store = store }

    /// Longest time the main thread didn't answer (a background thread pings it every 50 ms):
    /// the worst since launch, and the worst and count over 250 ms since the last report.
    nonisolated(unsafe) private static var stallWorst: TimeInterval = 0
    nonisolated(unsafe) private static var stallRecent: TimeInterval = 0
    nonisolated(unsafe) private static var stallCount = 0
    private static let stallLock = NSLock()

    private func watchMainThread() {
        Thread.detachNewThread {
            while true {
                let sent = Date()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let gap = Date().timeIntervalSince(sent)
                Self.stallLock.lock()
                Self.stallWorst = max(Self.stallWorst, gap)
                Self.stallRecent = max(Self.stallRecent, gap)
                if gap > 0.25 { Self.stallCount += 1 }
                Self.stallLock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    /// Row bodies drawn since launch (ConversationView's rows count themselves in DEBUG builds).
    nonisolated(unsafe) static var rowBodies = 0

    private func tick() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for file in files {
            let url = dir.appending(path: file)
            let id = UUID(uuidString: String(file.prefix(36)))
            if file == "lanpair.txt", let password = try? String(contentsOf: url, encoding: .utf8), let host = store.lanHosts.first {
                try? FileManager.default.removeItem(at: url)
                store.pair(lanHost: host, password: password.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if file.hasSuffix(".askagent"), let id, let agent = (try? String(contentsOf: url, encoding: .utf8)).flatMap({ UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                try? FileManager.default.removeItem(at: url)
                store.askAgents(id, agents: [agent], request: "debug ask from the phone")
            } else if file == "queuedemo.txt" {
                // "working" or "blocked": a made-up host with a queued session (screenshots, no Mac).
                let mode = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.debugShowQueueDemo(blocked: mode == "blocked")
            } else if file == "agents.txt" {
                try? FileManager.default.removeItem(at: url)
                store.loadAgentDetails()
            } else if file.hasSuffix(".agentapprove") || file.hasSuffix(".agentreject"), let id {
                // Optional content: the URL on the first line, the header on the second.
                let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").components(separatedBy: "\n")
                try? FileManager.default.removeItem(at: url)
                store.agentRegistration(id, approve: file.hasSuffix(".agentapprove"), url: lines.first.flatMap { $0.isEmpty ? nil : $0 },
                                        authHeader: lines.count > 1 && !lines[1].isEmpty ? lines[1] : nil)
            } else if file == "fix.txt", let text = try? String(contentsOf: url, encoding: .utf8),
                      let id = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try? FileManager.default.removeItem(at: url)
                store.fixDeploy(id)
            } else if file == "clear.txt" {
                // ServerPlan: "all", or failed deploy ids, cleared as the swipe / Clear All does.
                let words = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
                try? FileManager.default.removeItem(at: url)
                if words.first == "all" {
                    store.clearDeploys(store.serverPlan?.deploys.filter { $0.status == "failed" }.map(\.id) ?? [], all: true)
                } else {
                    store.clearDeploys(words.compactMap { Int($0) })
                }
            } else if file.hasPrefix("d_"), file.hasSuffix(".decide") {
                // A decision answered with the file's text, as a tap on an option does.
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: url)
                store.answerDecision(String(file.dropLast(7)), answer: text)
            } else if file.hasPrefix("a_"), file.hasSuffix(".reapprove") {
                // "Approve anyway" on a refused or expired approval, past its confirmation.
                try? FileManager.default.removeItem(at: url)
                let id = String(file.dropLast(10))
                if let resolved = store.approvalHistory?.first(where: { $0.id == id }) { store.reapproveApproval(resolved) }
            } else if file.hasPrefix("m_"), file.hasSuffix(".inbox") {
                // The inbox at that message, as a notification tap opens it.
                try? FileManager.default.removeItem(at: url)
                store.openInbox(at: String(file.dropLast(6)))
            } else if file == "portfoliopush.txt" {
                // The Portfolio on Waiting on you, as the daily digest's notification tap opens it.
                try? FileManager.default.removeItem(at: url)
                store.openPortfolio(waiting: true)
            } else if file == "decisionspush.txt" {
                // Your Decisions, as a decision's notification tap opens it.
                try? FileManager.default.removeItem(at: url)
                store.inboxUI.decisionsRequest = InboxShowRequest()
            } else if file == "inboxbeside.txt" {
                // iPad: "1" the inbox beside the session (Both), "0" not.
                let on = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "1"
                try? FileManager.default.removeItem(at: url)
                UserDefaults.standard.set(on, forKey: InboxPadMode.besideKey)
            } else if file == "inboxsend.txt", let text = try? String(contentsOf: url, encoding: .utf8) {
                // The composer's text sent (to the quoted message or the target), as Send does.
                try? FileManager.default.removeItem(at: url)
                store.inboxUI.draft = text
                store.sendInboxDraft()
            } else if file.hasPrefix("m_"), file.hasSuffix(".inboxreply") {
                // Reply quoted in the composer (no text).
                try? FileManager.default.removeItem(at: url)
                store.inboxUI.replyTo = String(file.dropLast(11))
            } else if file == "input.txt", let data = try? Data(contentsOf: url),
                      let events = try? JSONDecoder().decode([RemoteInput].self, from: data) {
                try? FileManager.default.removeItem(at: url)
                store.sendInput(events)
            } else if file == "touchpadpreview.txt" {
                // "on": the pad as if a Mac took input; "locked": with the permission note; "off".
                let mode = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.debugTouchpadPreview = mode == "on" ? true : mode == "locked" ? false : nil
            } else if file == "touchpadstate.txt" {
                let state = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.debugTouchpadState = state
            } else if file == "orient.txt" {
                // "landscape" or "portrait": the first window scene turns (simctl can't rotate).
                let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: text == "landscape" ? .landscapeRight : .portrait))
            } else if file == "tab.txt" {
                let tab = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.debugTab = tab
            } else if file == "show.txt" {
                // settings · files · newsession · addresses · licenses · homefiles · macsettings · macsettings:<category>
                let screen = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.debugScreen = screen
            } else if file == "macsetting.txt" {
                // "<key> bool true|false" · "<key> number 3" · "<key> string text" · "<key> action" · "load"
                let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                let parts = text.split(separator: " ", maxSplits: 2).map(String.init)
                if parts.first == "load" {
                    store.loadMacSettings()
                } else if parts.count >= 2 {
                    let value: RemoteSettingValue? = switch parts[1] {
                    case "bool": .bool(parts.count > 2 && parts[2] == "true")
                    case "number": parts.count > 2 ? Double(parts[2]).map { .number($0) } : nil
                    case "string": .string(parts.count > 2 ? parts[2] : "")
                    case "action": .action
                    default: nil
                    }
                    if let value { store.setMacSetting(parts[0], value) }
                }
            } else if file == "search.txt" || file == "filter.txt" {
                // The session list's search text / filter (all · waiting · working).
                let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                if file == "search.txt" { store.debugSearch = text } else { store.debugFilter = text }
            } else if file == "relaytest.txt" {
                // "ok": Mac Screen goes through a loopback forwarder to every address (plain sockets: the
                // in-app node's stand-in); "fail": through one whose dials fail; "off": the app's own relay.
                let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                if text == "off" { ScreenRelay.install(store.tailnet) } else { ScreenSharingRelay.current = DebugRelay(fails: text == "fail") }
            } else if file == "screen.txt" {
                // Empty: the paired Mac's screen (like claudedeck://screen); "tab": just the tab; "add": Add to Connections; else a vnc:// URL.
                let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                if text == "add" {
                    // Mac Screen › Add to Connections.
                    store.screenRequest = ScreenRequest(url: nil, connect: false)
                    if let host = ScreenTab.macHost(store) { ScreenSharingStore.shared.add(host: host, name: store.pairing?.hostName) }
                } else {
                    store.screenRequest = text == "tab" ? ScreenRequest(url: nil, connect: false) : ScreenRequest(url: text.isEmpty ? nil : URL(string: text))
                }
            } else if file == "pair.txt", let link = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.pair(link: link)
            } else if file == "start.txt", let prompt = try? String(contentsOf: url, encoding: .utf8), let project = store.projects.first {
                try? FileManager.default.removeItem(at: url)
                store.startSession(in: project.id, prompt: prompt)
            } else if file == "agy.txt", let prompt = try? String(contentsOf: url, encoding: .utf8), let project = store.projects.first {
                try? FileManager.default.removeItem(at: url)
                store.startAgent(RemoteTerminalAgent.antigravity, in: project.id, prompt: prompt)
            } else if file == "shell.txt", let command = try? String(contentsOf: url, encoding: .utf8), let project = store.projects.first {
                try? FileManager.default.removeItem(at: url)
                store.startShell(in: project.id, command: command)
                store.loadPastConversations(project.id)
            } else if file == "files.txt", let target = try? String(contentsOf: url, encoding: .utf8), let project = store.projects.first {
                try? FileManager.default.removeItem(at: url)
                store.listDirectory(project.id, path: "")
                store.readFile(project.id, path: target.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if file == "homefiles.txt" {
                // A folder in the Mac's home ("" = the home itself).
                let path = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: url)
                store.listDirectory(RemoteFiles.homeID, path: path)
            } else if file == "addresses.txt" {
                // One address per line, in order; empty: automatic.
                let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                try? FileManager.default.removeItem(at: url)
                store.addressOrder = lines
            } else if file.hasSuffix(".stop"), let id {
                try? FileManager.default.removeItem(at: url)
                store.stopSession(id)
            } else if file.hasSuffix(".resume"), let id {
                try? FileManager.default.removeItem(at: url)
                store.resumeSession(id)
            } else if file.hasSuffix(".open"), let id {
                try? FileManager.default.removeItem(at: url)
                store.open(id)
            } else if file.hasSuffix(".attach"), let id {
                try? FileManager.default.removeItem(at: url)
                let view = RemoteTerminalUIView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
                view.onInput = { [weak store] data in store?.sendTerminalInput(id, data: data) }
                terminals[id] = view
                store.attachTerminal(id, sink: view)
            } else if file.hasSuffix(".answer"), let id, let data = try? Data(contentsOf: url),
                      let answers = try? JSONDecoder().decode([QuestionAnswer].self, from: data),
                      let entry = store.conversations[id]?.entries.last(where: { $0.questions != nil }) {
                try? FileManager.default.removeItem(at: url)
                store.answerQuestion(id, toolUseID: entry.id, answers: answers)
            } else if file.hasSuffix(".files"), let id, let text = try? String(contentsOf: url, encoding: .utf8) {
                // The text as a message, with a drawn photo ("42") and a text file.
                try? FileManager.default.removeItem(at: url)
                let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200)).image { _ in
                    UIColor.white.setFill()
                    UIRectFill(CGRect(x: 0, y: 0, width: 400, height: 200))
                    ("42" as NSString).draw(at: CGPoint(x: 140, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 100)])
                }
                let files = [Attachment.photo(image.pngData()!, number: 1), Attachment.file(Data("The secret word is kiwi.\n".utf8), name: "my notes.txt")]
                store.sendPrompt(id, text: text, files: files.compactMap { $0?.upload })
            } else if file.hasSuffix(".pin"), let id, let project = store.projects.first(where: { $0.id == id }) {
                try? FileManager.default.removeItem(at: url)
                store.projectAction(id, .pin(!project.pinned))
            } else if file.hasSuffix(".renamefolder"), let id, let name = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.projectAction(id, .renameFolder(name.trimmingCharacters(in: .whitespacesAndNewlines)))
            } else if file.hasSuffix(".rename"), let id, let name = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.projectAction(id, .rename(name))
            } else if file == "addproject.txt", let path = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.browseFolder("")
                store.addProject(path.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if file.hasSuffix(".download"), let id, let path = try? String(contentsOf: url, encoding: .utf8) {
                // `<project>.download`: that file of the project; it lands in debug/downloaded/.
                try? FileManager.default.removeItem(at: url)
                let saved = dir.appending(path: "downloaded")
                store.transfers.onDownloaded = { file in
                    try? FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: saved.appending(path: file.lastPathComponent))
                    try? FileManager.default.copyItem(at: file, to: saved.appending(path: file.lastPathComponent))
                }
                store.transfers.download(id, path: path.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if file.hasSuffix(".upload"), let id, let text = try? String(contentsOf: url, encoding: .utf8) {
                // `<project>.upload`: "folder" then local file paths, one per line.
                try? FileManager.default.removeItem(at: url)
                var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let folder = lines.isEmpty ? "" : lines.removeFirst()
                for path in lines where !path.isEmpty { store.transfers.upload(URL(fileURLWithPath: path), to: id, folder: folder) }
            } else if file.hasSuffix(".insert"), let id, let text = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.sessionAction(id, .insert(text))
            } else if file.hasSuffix(".renamesession"), let id, let name = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.sessionAction(id, .rename(name))
            } else if file.hasSuffix(".mode"), let id {
                try? FileManager.default.removeItem(at: url)
                store.permissionMode(id, cycle: true)
            } else if file.hasSuffix(".window"), let id {
                try? FileManager.default.removeItem(at: url)
                store.newWindowRequest = RemoteStore.OpenRequest(session: id, scene: nil)
            } else if file.hasSuffix(".approve") || file.hasSuffix(".deny"), let id {
                try? FileManager.default.removeItem(at: url)
                store.answer(id, stamp: store.snapshot?.session(id)?.permissionStamp, approve: file.hasSuffix(".approve"))
            } else if file.hasSuffix(".older"), let id {
                // "Earlier messages", once per tick until the file's count runs out.
                let count = Int(((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
                if store.conversations[id]?.loadingOlder != true {
                    store.loadOlder(id)
                    if count > 1 { try? String(count - 1).write(to: url, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: url) }
                }
            } else if file == "track.txt" {
                // Like a finger on the screen: only common-mode timers and the main queue run meanwhile.
                let seconds = Double(((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 10
                try? FileManager.default.removeItem(at: url)
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { _ = RunLoop.main.run(mode: .tracking, before: Date().addingTimeInterval(0.05)) }
            } else if file.hasSuffix(".type"), let id, let text = try? String(contentsOf: url, encoding: .utf8) {
                try? FileManager.default.removeItem(at: url)
                store.sendTerminalInput(id, data: Data(text.replacingOccurrences(of: "\\r", with: "\r").utf8))
            }
        }
        let push = PushRegistration.shared
        var lines = ["projectError: \(store.projectError ?? "-") projectPaths=\(store.projects.map { "\($0.name)=\(($0.path ?? "-") as NSString).lastPathComponent)" })",
                     "addresses: \(store.addressesInOrder) custom=\(!store.addressOrder.isEmpty) mac=\(store.macOrdered) via=\(store.connectedVia ?? "-") home=\(store.snapshot?.homePath ?? "-")",
                     "connection: \(store.connection) modes=\(store.permissionModes.values.sorted()) sendingFiles=\(store.sendingFiles.count) promptError=\(store.promptError ?? "-") windows=\(store.scenes.map { "\($0.key.uuidString.prefix(8)):\($0.value?.uuidString.suffix(4) ?? "-")" }.sorted()) projects=\(store.projects.map { ($0.pinned ? "📌" : "") + $0.name })", "files: dirs=\(store.directories.values.map { $0.entries.map(\.name) }) file=\(store.files.values.map { "\($0.size):\($0.text?.prefix(30) ?? "")|\($0.error ?? "")" })",
                     "terminals: \(store.terminalStates) usage=\(store.snapshot?.usage.map { "\($0.fiveHour ?? -1)/\($0.week ?? -1)" } ?? "-") past=\(store.pastConversations.values.map(\.count))",
                     "home: \(store.folders[""].map { "\($0.path) \($0.folders.count) folders" } ?? "-") lan: \(store.lanHosts.map(\.name)) via=\(store.connectedVia ?? "-") pairing=\(store.pairing?.addresses ?? [])",
                     "push: token=\(push.token?.count ?? 0) env=\(PushRegistration.environment) error=\(push.lastError ?? "-")"]
        Self.stallLock.lock()
        lines.append(String(format: "main: worst=%.0fms recent=%.0fms stalls>250ms=%d rowBodies=%d", Self.stallWorst * 1000, Self.stallRecent * 1000, Self.stallCount, Self.rowBodies))
        Self.stallRecent = 0
        Self.stallLock.unlock()
        lines.append("agents: \(store.snapshot?.agents?.map(\.name) ?? []) pending=\(store.snapshot?.pendingAgents?.map { "\($0.id.uuidString) \($0.name) \($0.host)" } ?? [])")
        if let details = store.agentDetails {
            for agent in details.agents {
                lines.append("  agent \(agent.name) \(agent.kind) \(agent.target) async=\(agent.async) follows=\(agent.followedProjects) send=\(agent.canSendDirectly) claudeAsk=\(agent.claudeCanAsk) registered=\(agent.registered)")
            }
            lines.append("  activity \(details.activity.count): \(details.activity.prefix(3).map { "\($0.agent): \($0.summary)" })")
        }
        if let form = store.macSettings {
            lines.append("macSettings: \(form.categories.count) categories \(form.items.count) items error=\(store.macSettingsError ?? "-")")
            for item in form.items { lines.append("  ms \(item.id) \(item.enabled ? "" : "(off) ")\(item.control) | \(item.title)") }
        }
        lines.append("terminalAgents: \(store.snapshot?.terminalAgents?.map { "\($0.id) quotas=\($0.quotas?.map { "\($0.name):\($0.fiveHour ?? -1)/\($0.week ?? -1)" } ?? [])" } ?? []) antigravity=\(store.antigravity != nil)")
        for session in store.snapshot?.sessions ?? [] {
            lines.append("  \(session.id.uuidString) \(session.name) \(session.state.rawValue) kind=\(session.kind ?? "-") agent=\(session.terminalAgent ?? "-") stamp=\(session.permissionStamp.map { String($0) } ?? "-") unseen=\(session.unseen)"
                + (store.program(of: session).map { " program=\($0.state)\($0.exitCode.map { ":\($0)" } ?? "")" } ?? ""))
        }
        if let dashboard = store.dashboard {
            lines.append("dashboard: working=\(dashboard.working) waiting=\(dashboard.waiting) yourTurn=\(dashboard.yourTurn) lines=\(dashboard.linesAdded.map(String.init) ?? "-") "
                + "list=\(dashboard.waitingList.map { "\($0.name):\($0.reason)" }) 5h=\(dashboard.fiveHour.map { "\($0.usedPercent)" } ?? "-") week=\(dashboard.week.map { "\($0.usedPercent)" } ?? "-")")
        }
        if let plan = store.serverPlan {
            lines.append("serverPlan: servers=\(plan.servers.map { "\($0.name):\($0.status)" }) projects=\(plan.projects?.count ?? -1) failed=\(plan.deploys.filter { $0.status == "failed" }.map(\.id)) repairing=\(store.repairingDeploys.sorted()) error=\(store.serverPlanError ?? "-")")
        }
        if let simulators = store.simulators {
            lines.append("simulators: \(simulators.map { "\($0.name):\($0.state):\($0.sessionIDs.count)" })")
        }
        if let inbox = store.inbox {
            let entries = store.inboxEntries()
            lines.append("inbox: messages=\(store.inboxMessages.count) entries=\(entries.count) unread=\(inbox.unread) badge=\(inbox.badge) "
                + "older=\(store.inboxHasOlder) cut=\(store.inboxCut.count) sending=\(store.inboxUI.sending != nil) error=\(store.inboxUI.sendError ?? "-") "
                + "last=\(entries.last.map { "\($0.id) \($0.date.timeIntervalSince1970)" } ?? "-")")
        }
        lines.append("screensharing: session=\(ScreenSharingStore.shared.hasSession)")
        lines.append("input: supports=\(store.supportsInput) allowed=\(store.inputAllowed.map { String($0) } ?? "-") "
            + "keys=\(KeyCaptureView.current.map { "window=\($0.window != nil) first=\($0.isFirstResponder) mac=\($0.inputView != nil)" } ?? "-")")
        lines.append("connectionLog: \(store.connectionLog.entries.count)")
        for (id, conversation) in store.conversations {
            let questions = conversation.entries.filter { $0.questions != nil }.map { "\($0.id.suffix(6)):\($0.questions?.count ?? 0)q:\($0.result == nil ? "open" : "done")" }
            let pending = conversation.entries.filter { $0.kind == .tool && $0.result == nil }.map { String($0.id.suffix(8)) }
            lines.append("  conversation \(id.uuidString) entries=\(conversation.entries.count) questions=\(questions) pending=\(pending) last=\(conversation.entries.last.map { "\($0.id.suffix(8)) \($0.text.prefix(30))" } ?? "-")")
        }
        for item in store.transfers.items {
            lines.append("  transfer \(item.upload ? "up" : "down") \(item.name) \(item.done)/\(item.total) finished=\(item.finished) error=\(item.error ?? "-")")
        }
        for (id, view) in store.debugTerminals() {
            let terminal = view.terminal.getTerminal()
            let text = (0..<terminal.rows).map { row in
                (0..<terminal.cols).map { col in
                    let c = terminal.getCharacter(col: col, row: row) ?? " "
                    return c == "\u{0}" ? " " : String(c)
                }.joined().replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }.joined(separator: "\n")
            try? "\(terminal.cols)x\(terminal.rows)\n\(text)".write(to: dir.appending(path: "screen-\(id.uuidString).txt"), atomically: true, encoding: .utf8)
        }
        try? lines.joined(separator: "\n").write(to: dir.appending(path: "remote.txt"), atomically: true, encoding: .utf8)
    }
}

/// relaytest.txt: every address through a `LoopbackForwarder`, dialed with plain sockets (or failing).
private final class DebugRelay: ConnectionRelay, @unchecked Sendable {
    private let dialer: DebugDialer
    private let lock = NSLock()
    private var forwarders: [String: LoopbackForwarder] = [:]

    init(fails: Bool) { dialer = DebugDialer(fails: fails) }

    func relayedAddress(host: String, port: Int) -> (host: String, port: Int)? {
        guard host != "127.0.0.1", let target = UInt16(exactly: port) else { return nil }
        return lock.withLock {
            if let forwarder = forwarders["\(host)|\(port)"], forwarder.isListening { return ("127.0.0.1", Int(forwarder.localPort)) }
            guard let forwarder = LoopbackForwarder(host: host, port: target, dialer: dialer) else { return nil }
            forwarders["\(host)|\(port)"] = forwarder
            return ("127.0.0.1", Int(forwarder.localPort))
        }
    }

    func answers(host: String, port: Int, timeout: TimeInterval) async -> Bool? {
        guard host != "127.0.0.1" else { return nil }
        return !dialer.fails
    }
}

private final class DebugDialer: RemoteDialer {
    let fails: Bool
    init(fails: Bool) { self.fails = fails }

    func dial(host: String, port: UInt16, completion: @escaping @Sendable (Result<Int32, Error>) -> Void) {
        DispatchQueue.global().async { [fails] in
            guard !fails else { return completion(.failure(POSIXError(.EHOSTUNREACH))) }
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                                 ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &list) == 0, let info = list else {
                return completion(.failure(POSIXError(.EHOSTUNREACH)))
            }
            defer { freeaddrinfo(list) }
            let fd = socket(info.pointee.ai_family, SOCK_STREAM, 0)
            guard fd >= 0, connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
                if fd >= 0 { close(fd) }
                return completion(.failure(POSIXError(.ECONNREFUSED)))
            }
            completion(.success(fd))
        }
    }
}
#endif
