import Foundation

/// A Claude session whose process ended at once with exit status 127 (or 126): the login shell couldn't
/// find the `claude` it was told to exec. That happens when the CLI updates itself in the same
/// moment (npm removes the old package before the new one is in place), so the start is tried
/// again a few times once the binary is back, instead of leaving the session stopped.
public enum MissingClaudeRetry {
    /// Waits before each new attempt (seconds); its count is the number of attempts.
    public static let delays: [TimeInterval] = [3, 8, 20, 45]
    /// Only a start that ended this soon counts (a running session that hits 127 later is not this).
    public static let window: TimeInterval = 30

    /// The shell's "command not found" (127) or "found but can't run" (126, a half-written binary
    /// mid-update), from a wait status (local terminals) or the helper's encoded one
    /// (`waitStatus(code:signal:)`).
    public static func isCommandNotFound(waitStatus: Int32) -> Bool {
        let code = (waitStatus >> 8) & 0xff
        return waitStatus & 0x7f == 0 && (code == 127 || code == 126)
    }

    /// A wait status from the session helper's separate exit code and signal, so both kinds of
    /// terminal report their end the same way.
    public static func waitStatus(code: Int32?, signal: Int32?) -> Int32? {
        if let signal, signal > 0 { return signal & 0x7f }
        return code.map { ($0 & 0xff) << 8 }
    }

    /// How long to wait before attempt number `attempt` (0-based), or nil when the start isn't
    /// retried: it ran longer than `window`, or the attempts are used up.
    public static func delay(attempt: Int, ranFor: TimeInterval) -> TimeInterval? {
        guard ranFor < window, attempt >= 0, attempt < delays.count else { return nil }
        return delays[attempt]
    }
}
