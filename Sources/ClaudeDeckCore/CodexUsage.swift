import Foundation

/// The ChatGPT account's Codex quota (`codex app-server`, `account/rateLimits/read`): a primary
/// and an optional secondary window, each with its length (5 hours, a week, 30 days on the free
/// plan). docs/codex-plan.md. The account id in the answer is never kept.
public struct CodexUsage: Codable, Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        /// Used, 0…100.
        public var usedPercent: Double
        public var minutes: Int?
        public var resetsAt: Date?

        public init(usedPercent: Double, minutes: Int?, resetsAt: Date?) {
            self.usedPercent = usedPercent
            self.minutes = minutes
            self.resetsAt = resetsAt
        }

        /// "5h", "week", "30d": from the window's length.
        public var label: String {
            guard let minutes, minutes > 0 else { return "limit" }
            if minutes == 7 * 24 * 60 { return "week" }
            if minutes % (24 * 60) == 0 { return "\(minutes / (24 * 60))d" }
            if minutes % 60 == 0 { return "\(minutes / 60)h" }
            return "\(minutes)m"
        }

        /// Up to a day: the short window (the 5-hour meter); longer ones are the long window.
        public var isShort: Bool { (minutes ?? 0) <= 24 * 60 }

        public var usageWindow: UsageWindow { UsageWindow(usedPercent: usedPercent, resetsAt: resetsAt) }
    }

    public var windows: [Window]
    /// Some quota is used (1% or more once rounded): an account nobody uses shows no limits.
    public var isInUse: Bool { windows.contains { $0.usedPercent >= 0.5 } }
    /// "free", "plus", "pro"…
    public var plan: String?
    /// The limit is reached (a rate limit or the spend control).
    public var limited: Bool
    public var fetchedAt: Date

    public init(windows: [Window], plan: String?, limited: Bool, fetchedAt: Date) {
        self.windows = windows
        self.plan = plan
        self.limited = limited
        self.fetchedAt = fetchedAt
    }

    public var shortWindow: Window? { windows.first { $0.isShort } }
    public var longWindow: Window? { windows.first { !$0.isShort } }

    /// The fuller window (what limits it now).
    public var tightest: Window? { windows.max { $0.usedPercent < $1.usedPercent } }

    /// One line for `claudedeck account list`: "Codex (free): 30d 4%".
    public func listLine() -> String {
        let parts = windows.map { "\($0.label) \(Int($0.usedPercent.rounded()))%" }
        let head = "Codex" + (plan.map { " (\($0))" } ?? "")
        return head + ": " + (parts.isEmpty ? "no quota" : parts.joined(separator: " · ")) + (limited ? " · limited" : "")
    }

    /// Parses the `result` of `account/rateLimits/read` (or the whole JSON-RPC answer).
    public static func parse(_ data: Data, now: Date = Date()) -> CodexUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let result = (object["result"] as? [String: Any]) ?? object
        guard let limits = result["rateLimits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let raw = limits[key] as? [String: Any], let used = (raw["usedPercent"] as? NSNumber)?.doubleValue else { return nil }
            let minutes = (raw["windowDurationMins"] as? NSNumber)?.intValue
            let reset = (raw["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return Window(usedPercent: min(max(used, 0), 100), minutes: minutes, resetsAt: reset)
        }
        let windows = [window("primary"), window("secondary")].compactMap { $0 }
        let reached = !(limits["rateLimitReachedType"] is NSNull) && limits["rateLimitReachedType"] != nil
        let spend = (limits["spendControlReached"] as? Bool) ?? false
        let allowed = (result["ordinaryUsageAllowed"] as? Bool) ?? true
        return CodexUsage(windows: windows, plan: limits["planType"] as? String,
                          limited: reached || spend || !allowed, fetchedAt: now)
    }
}
