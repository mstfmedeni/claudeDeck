import Foundation

/// Guards for the app's JSON stores (inbox, decisions, portfolio): a file that can't be read in
/// full is copied aside before the app saves over it, so nothing is lost for good.
public enum StoreSafety {
    /// The file's bytes; a file that exists but can't be read yet (another process replacing
    /// it) is tried a few more times. nil: no file, or unreadable (a copy is attempted).
    public static func read(_ url: URL, attempts: Int = 5) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        for attempt in 1...max(1, attempts) {
            if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
            if attempt < attempts { Thread.sleep(forTimeInterval: 0.05) }
        }
        keepCopy(of: url, reason: "unreadable")
        return nil
    }

    /// The number of entries in the top-level array `key` of a JSON object (0 if none).
    public static func count(of key: String, in data: Data) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object[key] as? [Any] else { return 0 }
        return list.count
    }

    /// Copies `url` to `<name>.<reason>-<yyyyMMdd-HHmmss>.json` beside it (kept, never pruned).
    @discardableResult
    public static func keepCopy(of url: URL, reason: String, now: Date = Date()) -> URL? {
        let target = sibling(of: url, reason: reason, now: now)
        do {
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// Renames `url` the same way (a one-time import that ran).
    public static func retire(_ url: URL, as reason: String, now: Date = Date()) {
        try? FileManager.default.moveItem(at: url, to: sibling(of: url, reason: reason, now: now))
    }

    static func sibling(of url: URL, reason: String, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appending(path: "\(base).\(reason)-\(formatter.string(from: now)).json")
    }
}

/// An array element decoded on its own: one that can't be read is nil, not an error for the
/// whole array.
struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
