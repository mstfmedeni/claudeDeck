import ClaudeDeckCore
import Foundation
import Observation

/// Reads the ChatGPT account's Codex quota (every 10 minutes, and on demand) while Codex is on
/// and installed: starts `codex app-server`, asks `account/rateLimits/read`, and stops it.
/// Shown in the sidebar footer under the Claude meters and on the phones. docs/codex-plan.md.
@MainActor @Observable
final class CodexUsageMonitor {
    private(set) var usage: CodexUsage?
    private(set) var lastError: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    /// After each read or stop (the phones' snapshot carries the quota).
    @ObservationIgnored var onChange: (() -> Void)?

    static let interval: TimeInterval = 600

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    /// Codex was turned off in Settings: no polling, nothing shown.
    func stop() {
        timer?.invalidate()
        timer = nil
        guard usage != nil || lastError != nil else { return }
        usage = nil
        lastError = nil
        onChange?()
    }

    func refresh() {
        guard !running, timer != nil else { return }
        running = true
        Task {
            let data = await Task.detached { () -> Data? in
                guard let codex = TerminalAgent.codex.locate() else { return nil }
                return Self.readRateLimits(codex)
            }.value
            running = false
            guard timer != nil else { return }
            if let data, let parsed = CodexUsage.parse(data) {
                usage = parsed
                lastError = nil
            } else {
                usage = nil
                lastError = String(localized: "Couldn't read Codex usage (signed in?)")
            }
            onChange?()
        }
    }

    /// One JSON-RPC exchange over the app server's stdio; the `account/rateLimits/read` answer,
    /// or nil. The server is killed after 30 s whatever happens.
    nonisolated static func readRateLimits(_ codex: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codex)
        process.arguments = ["app-server"]
        var env = ProcessInfo.processInfo.environment
        // npm's codex is a node script: node must be on PATH.
        env["PATH"] = URL(fileURLWithPath: codex).deletingLastPathComponent().path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
        defer { if process.isRunning { process.terminate() } }
        let requests = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"claudedeck","version":"1"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read"}"#,
        ]
        // Throws (rather than raising) if it already quit.
        guard (try? input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))) != nil else { return nil }
        var buffer = Data()
        let handle = output.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { return nil } // closed (killed at the deadline, or it quit)
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (object["id"] as? NSNumber)?.intValue == 2 else { continue }
                return object["result"] == nil ? nil : Data(line)
            }
        }
    }
}
