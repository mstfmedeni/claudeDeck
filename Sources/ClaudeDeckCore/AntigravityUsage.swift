import Foundation

/// The Antigravity account's quota (`agy usage --json`): model groups (Gemini; Claude and GPT),
/// each with a weekly and a 5-hour bucket. Shown next to the Claude accounts' usage.
public struct AntigravityUsage: Codable, Sendable, Equatable {
    public struct Bucket: Codable, Sendable, Equatable {
        public var id: String
        /// "weekly" or "5h".
        public var window: String
        /// 0…1; nil when agy doesn't know it.
        public var remaining: Double?
        public var resetsAt: Date?

        public init(id: String, window: String, remaining: Double?, resetsAt: Date?) {
            self.id = id
            self.window = window
            self.remaining = remaining
            self.resetsAt = resetsAt
        }

        /// As a Claude usage window, for the same meters.
        public var usageWindow: UsageWindow? {
            remaining.map { UsageWindow(usedPercent: (1 - min(max($0, 0), 1)) * 100, resetsAt: resetsAt) }
        }

        /// Used, 0…100, rounded.
        public var usedPercent: Int? { remaining.map { Int(((1 - min(max($0, 0), 1)) * 100).rounded()) } }
    }

    public struct Group: Codable, Sendable, Equatable {
        public var name: String
        public var buckets: [Bucket]

        public init(name: String, buckets: [Bucket]) {
            self.name = name
            self.buckets = buckets
        }

        /// "Gemini", "Claude/GPT": short enough for the sidebar.
        public var shortName: String {
            let lower = name.lowercased()
            if lower.hasPrefix("gemini") { return "Gemini" }
            if lower.contains("claude") || lower.contains("gpt") { return "Claude/GPT" }
            return name
        }

        /// The fuller of its buckets (what limits it now).
        public var tightest: Bucket? {
            buckets.filter { $0.remaining != nil }.min { $0.remaining! < $1.remaining! }
        }
    }

    public var groups: [Group]
    /// Some quota is used: an account nobody uses shows no limits.
    public var isInUse: Bool { groups.contains { $0.buckets.contains { ($0.usedPercent ?? 0) > 0 } } }
    public var fetchedAt: Date

    public init(groups: [Group], fetchedAt: Date) {
        self.groups = groups
        self.fetchedAt = fetchedAt
    }

    /// One line for `claudedeck account list`: "Antigravity (agy): Gemini weekly 30% · 5h 12%; Claude/GPT …".
    public func listLine() -> String {
        let parts = groups.map { group -> String in
            let windows = group.buckets.compactMap { bucket -> String? in
                guard let used = bucket.usedPercent else { return nil }
                let window = bucket.window == "weekly" ? "weekly" : bucket.window
                return "\(window) \(used)%"
            }
            return group.shortName + " " + (windows.isEmpty ? "?" : windows.joined(separator: " · "))
        }
        return "Antigravity (agy): " + (parts.isEmpty ? "no quota" : parts.joined(separator: "; "))
    }

    /// Parses `agy usage --json`. nil when it isn't a successful usage answer (e.g. signed out).
    public static func parse(_ data: Data, now: Date = Date()) -> AntigravityUsage? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["status"] as? String) == "SUCCESS",
              let command = root["command"] as? [String: Any],
              let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        let parsed = groups.compactMap { group -> Group? in
            guard let name = group["name"] as? String else { return nil }
            let buckets = (group["buckets"] as? [[String: Any]] ?? []).compactMap { bucket -> Bucket? in
                guard let id = bucket["id"] as? String else { return nil }
                return Bucket(id: id, window: bucket["window"] as? String ?? "",
                              remaining: (bucket["remaining_fraction"] as? NSNumber)?.doubleValue,
                              resetsAt: (bucket["reset_time"] as? String).flatMap(iso.date(from:)))
            }
            return Group(name: name, buckets: buckets)
        }
        guard !parsed.isEmpty else { return nil }
        return AntigravityUsage(groups: parsed, fetchedAt: now)
    }
}
