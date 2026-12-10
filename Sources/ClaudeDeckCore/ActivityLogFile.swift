import Foundation

/// The Activity Log on disk (`activity.log` next to deck.json): one line per entry, so what
/// ClaudeDeck did to a session (closes, account moves, resumes, stall restarts) can still be
/// read after the fact — the in-app list keeps only the last few hundred and is lost on quit.
/// Rotated to `activity.log.1` once it passes `maxBytes`.
public final class ActivityLogFile: @unchecked Sendable {
    public let url: URL
    public let maxBytes: UInt64
    private let queue = DispatchQueue(label: "ClaudeDeck.activity-log")

    public init(directory: URL, maxBytes: UInt64 = 4 * 1024 * 1024) {
        url = directory.appending(path: "activity.log")
        self.maxBytes = maxBytes
    }

    /// `2026-12-11T01:02:03Z ← AppFactory · AppFactory: claudedeck send → Claude · X`
    /// (`←` inbound, `→` outbound, `!` when it failed). Newlines in the summary become spaces.
    public static func line(date: Date, inbound: Bool, agent: String, summary: String, ok: Bool) -> String {
        let stamp = date.formatted(.iso8601)
        let arrow = inbound ? "←" : "→"
        let flat = summary.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        return "\(stamp) \(arrow)\(ok ? "" : " !") \(agent): \(flat)\n"
    }

    public func append(date: Date = Date(), inbound: Bool, agent: String, summary: String, ok: Bool) {
        let data = Data(Self.line(date: date, inbound: inbound, agent: agent, summary: summary, ok: ok).utf8)
        queue.async { [url, maxBytes] in Self.write(data, to: url, maxBytes: maxBytes) }
    }

    /// Waits for the writes queued so far (tests).
    public func flush() { queue.sync {} }

    private static func write(_ data: Data, to url: URL, maxBytes: UInt64) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber, size.uint64Value >= maxBytes {
            let old = url.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
