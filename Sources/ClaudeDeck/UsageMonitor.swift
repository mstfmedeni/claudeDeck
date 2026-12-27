import AppKit
import ClaudeDeckCore
import Foundation
import Observation
import os

private let usageLog = Logger(subsystem: "co.codemagnet.ClaudeDeck", category: "usage")

/// Polls the Claude plan's 5-hour / weekly usage while the app runs.
///
/// Uses Claude Code's own OAuth access token strictly read-only: it is read from the Keychain item
/// (or `~/.claude/.credentials.json`) for each request, never refreshed, rotated, stored or logged.
/// Missing or expired credentials make the meter "unavailable" (hidden) — Claude Code refreshes
/// its token itself the next time it runs.
@MainActor
@Observable
final class UsageMonitor {
    private(set) var state: UsageState = .idle
    /// Why there's no usage to show, when there isn't (Settings › Accounts says it).
    private(set) var unavailableReason: UnavailableReason?
    /// The last usage read, kept while it can't be read (an expired token on an account nothing
    /// runs on): choosing an account goes by it (a window whose reset passed counts as empty)
    /// instead of taking an unreadable account for a free one.
    private(set) var lastKnownUsage: ClaudeUsage?
    /// After every fetch (AppModel re-checks where sessions run).
    @ObservationIgnored var onUpdate: (@MainActor () -> Void)?

    enum UnavailableReason: Equatable {
        /// The login couldn't be read: no Keychain item, or macOS is asking whether ClaudeDeck may
        /// read it (answered with `allowKeychainAccess`).
        case noToken
        /// The login expired or was revoked (Claude Code refreshes it the next time it runs there).
        case expired
        /// The account has no plan usage to report.
        case noPlanUsage
    }
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lastFetch: Date = .distantPast
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    /// The account's `CLAUDE_CONFIG_DIR` (nil: the default setup) and its place among the
    /// accounts (the demo's fixtures differ per account).
    @ObservationIgnored let configDir: String?
    @ObservationIgnored let demoIndex: Int

    init(configDir: String? = nil, demoIndex: Int = 0) {
        self.configDir = configDir
        self.demoIndex = demoIndex
    }

    func start() {
        guard pollTask == nil else { return }
        // A sleeping Mac skips polls: read again right after it wakes.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh(force: true) }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(force: true)
                let delay = ClaudeUsageAPI.nextDelay(failures: self?.failures ?? 0)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    /// Polling, and the next fetch is well past due. On 2026-12-27 the poll loop went 15 hours
    /// without a fetch (the meter vanished while a manual refresh worked), so the account watch
    /// checks this every 30 s and fetches itself.
    var isOverdue: Bool {
        guard pollTask != nil, inFlight == nil else { return false }
        return Date().timeIntervalSince(lastFetch) > ClaudeUsageAPI.nextDelay(failures: failures) + 120
    }

    /// Fetches now unless a fetch happened within the last minute (opening the popover, or right
    /// before continuing a session that hit the limit).
    func refresh(force: Bool = false) async {
        if let inFlight { return await inFlight.value }
        guard force || Date().timeIntervalSince(lastFetch) > 60 else { return }
        let task = Task { await fetch() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Settings › Accounts › "Allow access": reads the login once with time for macOS's
    /// "ClaudeDeck wants to use the Keychain item" question (2 minutes) so the owner can choose
    /// Always Allow; the background checks then read it without asking.
    func allowKeychainAccess() async {
        lastFetch = Date()
        let configDir = configDir
        let result = await Task.detached(priority: .userInitiated) { await Self.load(configDir: configDir, keychainWait: 120) }.value
        apply(result)
    }

    private func fetch() async {
        lastFetch = Date()
        if AppModel.isDemo {
            apply(Self.demoResult(index: demoIndex))
            return
        }
        let configDir = configDir
        let result = await Task.detached(priority: .utility) { await Self.load(configDir: configDir) }.value
        apply(result)
    }

    private func apply(_ result: LoadResult) {
        switch result {
        case .usage(let usage):
            unavailableReason = nil
            failures = 0
            state = usage.isEmpty ? .unavailable : .ok(usage)
            if !usage.isEmpty { lastKnownUsage = usage }
        case .unavailable(let reason):
            failures = 0
            unavailableReason = reason
            usageLog.info("Usage unavailable for \(self.configDir ?? "the default account", privacy: .public): \(String(describing: reason), privacy: .public)")
            state = .unavailable
        case .failed(let reason):
            failures += 1
            usageLog.info("Usage fetch failed: \(reason, privacy: .public)")
            state = .failed(last: state.usage)
        }
        onUpdate?()
    }

    private enum LoadResult: Sendable {
        case usage(ClaudeUsage)
        case unavailable(UnavailableReason)
        case failed(String)
    }

    /// Off the main actor: read the token, call the endpoint. The token stays in this function.
    nonisolated private static func load(configDir: String?, keychainWait: Double = 5) async -> LoadResult {
        guard let token = readAccessToken(configDir: configDir, wait: keychainWait) else { return .unavailable(.noToken) }
        var request = URLRequest(url: ClaudeUsageAPI.url, timeoutInterval: 10)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(ClaudeUsageAPI.betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue(ClaudeUsageAPI.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 401: Claude Code's token expired or was revoked; 403: no plan usage for this account.
            if status == 401 { return .unavailable(.expired) }
            if status == 403 { return .unavailable(.noPlanUsage) }
            guard (200..<300).contains(status) else { return .failed("HTTP \(status)") }
            guard let usage = ClaudeUsageAPI.parse(data) else { return .failed("unreadable response") }
            return .usage(usage)
        } catch {
            return .failed((error as? URLError).map { "URLError \($0.code.rawValue)" } ?? "request error")
        }
    }

    /// Claude Code keeps its credentials in the login Keychain ("Claude Code-credentials"; for
    /// another config folder "Claude Code-credentials-<hash>", see ClaudeAccounts.keychainService)
    /// on macOS, elsewhere in `<config folder>/.credentials.json`. Read through `security`, the
    /// same tool Claude Code uses.
    nonisolated private static func readAccessToken(configDir: String?, wait: Double = 5) -> String? {
        let user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let service = ClaudeAccounts.keychainService(configDir: configDir)
        for account in [nil, user] {
            var args = ["find-generic-password", "-s", service]
            if let account { args += ["-a", account] }
            args.append("-w")
            if let blob = runSecurity(args, wait: wait), let token = ClaudeUsageAPI.accessToken(fromCredentials: blob) {
                return token
            }
        }
        let file = ClaudeAccounts.credentialsFile(configDir: configDir, home: FileManager.default.homeDirectoryForCurrentUser.path)
        guard let blob = try? Data(contentsOf: file) else { return nil }
        return ClaudeUsageAPI.accessToken(fromCredentials: blob)
    }

    nonisolated private static func runSecurity(_ args: [String], wait: Double = 5) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Read while it runs (a full pipe would block it); never hang on a Keychain prompt: 5 s.
        let box = DataBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        guard done.wait(timeout: .now() + wait) == .success else {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? box.data : nil
    }

    private final class DataBox: @unchecked Sendable { var data: Data? }

    /// Fixture for tools/demo.sh (no Keychain, no network): 62 % at launch, climbing about
    /// 24 % an hour (the dashboard's burn-down has a slope to project). Other accounts start at
    /// 97 % (near the limit), 18 %, 40 %, … in the order they were added.
    private static let demoLaunch = Date()

    /// `CLAUDEDECK_DEMO_USAGE` overrides the fixture per account (default first, then in the
    /// order they were added), comma-separated: a number is a fixed 5-hour percent (100: used up
    /// for two hours), `wN` a fixed weekly percent (`w100`: used up for a day), `unknown` usage
    /// that can't be read; an empty or missing entry keeps the fixture. Read on every fetch.
    private static func demoResult(index: Int) -> LoadResult {
        let entries = (ProcessInfo.processInfo.environment["CLAUDEDECK_DEMO_USAGE"] ?? "")
            .split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let entry = index < entries.count ? entries[index] : ""
        let now = Date()
        if entry == "unknown" { return .unavailable(.expired) }
        if entry.hasPrefix("w"), let percent = Double(entry.dropFirst()) {
            return .usage(ClaudeUsage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: percent, resetsAt: demoLaunch.addingTimeInterval(86400)),
                                      fetchedAt: now))
        }
        if let percent = Double(entry) {
            return .usage(ClaudeUsage(fiveHour: UsageWindow(usedPercent: percent, resetsAt: demoLaunch.addingTimeInterval(2 * 3600)),
                                      sevenDay: UsageWindow(usedPercent: 20, resetsAt: demoLaunch.addingTimeInterval(4 * 86400)),
                                      fetchedAt: now))
        }
        return .usage(demoUsage(index: index))
    }

    private static func demoUsage(index: Int) -> ClaudeUsage {
        let now = Date()
        let minutes = now.timeIntervalSince(demoLaunch) / 60
        let start: Double = index == 0 ? 62 : [97, 18, 40][(index - 1) % 3]
        return ClaudeUsage(
            fiveHour: UsageWindow(usedPercent: min(99, start + minutes * 0.4), resetsAt: demoLaunch.addingTimeInterval(130 * 60)),
            sevenDay: UsageWindow(usedPercent: 18 + minutes * 0.002, resetsAt: demoLaunch.addingTimeInterval(4 * 86400 + 6 * 3600)),
            fetchedAt: now
        )
    }
}
