import Foundation

extension TerminalAgent {
    /// Where Homebrew or the agent's installer usually put it.
    var knownPaths: [String] {
        let home = NSHomeDirectory()
        switch self {
        case .antigravity: return ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", home + "/.local/bin/agy"]
        case .codex: return ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", home + "/.local/bin/codex"]
        }
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var paths: [TerminalAgent: String] = [:]
    }
    private static let cache = Cache()

    /// Absolute path of the agent CLI, or nil. The stand-in (`executableOverride`) wins; then the
    /// known install paths; then the login shell (npm installs like Codex live under ~/.nvm, which a
    /// GUI app's PATH doesn't have). A hit is cached while the file stays; a miss is not (the user
    /// may install it while the app runs). Blocks for up to ~16 s on a miss: call off the main actor.
    public func locate() -> String? {
        if let override = executableOverride { return override }
        Self.cache.lock.lock()
        if let path = Self.cache.paths[self], FileManager.default.isExecutableFile(atPath: path) {
            Self.cache.lock.unlock()
            return path
        }
        Self.cache.lock.unlock()
        let found = knownPaths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? Self.loginShellLookup(executable)
        Self.cache.lock.lock()
        Self.cache.paths[self] = found
        Self.cache.lock.unlock()
        return found
    }

    /// The cached path without a lookup (main actor safe): nil until `locate()` found it.
    public var cachedPath: String? {
        if let override = executableOverride { return override }
        if let known = knownPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return known }
        Self.cache.lock.lock()
        defer { Self.cache.lock.unlock() }
        return Self.cache.paths[self].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    }

    static func loginShellLookup(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        let shell = env["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        for flags in ["-lc", "-lic"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: shell)
            p.arguments = [flags, "command -v \(name)"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            // A prompting or slow rc file must not hang the caller.
            let deadline = Date().addingTimeInterval(8)
            while p.isRunning && Date() < deadline { usleep(50_000) }
            if p.isRunning { p.terminate(); continue }
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if let line = text.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces),
               line.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: line) {
                return line
            }
        }
        return nil
    }

    /// The marker file next to the `claudedeck` script that tells it the agent is turned off in
    /// Settings (`claudedeck new --agent` is refused by the app; `agy run`/`codex run` run in the script).
    public var disabledMarkerName: String { "agent-off-\(rawValue)" }
}

extension DeckSettings {
    /// Whether Settings lets this agent be started.
    public func allows(_ agent: TerminalAgent) -> Bool {
        switch agent {
        case .antigravity: antigravityEnabled
        case .codex: codexEnabled
        }
    }
}
