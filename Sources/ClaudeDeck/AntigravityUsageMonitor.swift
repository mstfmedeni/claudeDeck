import ClaudeDeckCore
import Foundation
import Observation

/// Polls `agy usage --json` (every 10 minutes, and on demand) while agy is installed.
/// Shown in the sidebar footer under the Claude meters and in the usage details.
@MainActor @Observable
final class AntigravityUsageMonitor {
    private(set) var usage: AntigravityUsage?
    private(set) var lastError: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    /// After each successful read (the phones' snapshot carries the quota).
    @ObservationIgnored var onChange: (() -> Void)?

    static let interval: TimeInterval = 600

    /// `agy` to run: the stand-in (`CLAUDEDECK_AGY_PATH`) or the installed one; nil if neither.
    static var executable: String? { TerminalAgent.antigravity.cachedPath }

    func start() {
        guard timer == nil, Self.executable != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    /// Antigravity was turned off in Settings: no polling, nothing shown.
    func stop() {
        timer?.invalidate()
        timer = nil
        guard usage != nil || lastError != nil else { return }
        usage = nil
        lastError = nil
        onChange?()
    }

    func refresh() {
        guard !running, timer != nil, let agy = Self.executable else { return }
        running = true
        Task {
            let data = await Task.detached { Self.run(agy) }.value
            running = false
            guard timer != nil else { return } // stopped meanwhile
            if let data, let parsed = AntigravityUsage.parse(data) {
                usage = parsed
                lastError = nil
                onChange?()
            } else {
                lastError = String(localized: "Couldn't read Antigravity usage (signed in?)")
            }
        }
    }

    nonisolated private static func run(_ agy: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: agy)
        process.arguments = ["usage", "--json"]
        var env = ProcessInfo.processInfo.environment
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        env["AGY_CLI_OSC7501"] = "off"
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // agy answers in a few seconds; never hold the poller on a hung one.
        let deadline = DispatchTime.now() + 30
        DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
