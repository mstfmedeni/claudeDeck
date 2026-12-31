import Foundation

// `claudedeck server logs SERVER CONTAINER --saved [--file F] [--tail N]`: read-only access to the
// log files ServerPlan keeps for a container (GET …/containers/NAME/saved-logs). The answer's
// shape is read tolerantly: plain text, or JSON with the lines, the text, or the file list.

extension ServerPlanCLI {
    /// Empty (the list) or one plain file name: no path separators, no "..", at most 200 characters.
    public static func isValidSavedLogFile(_ file: String) -> Bool {
        guard !file.isEmpty else { return true }
        guard file.count <= 200, file != ".", file != "..", !file.contains("/"), !file.contains("\\") else { return false }
        return file.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    /// The panel's answer as CLI output: log lines one per line, a file list as a table, anything
    /// else as it came.
    public static func savedLogsOutcome(_ data: Data) -> Outcome {
        let body = (try? JSONSerialization.jsonObject(with: data)).flatMap { value -> [String: Any]? in
            if let object = value as? [String: Any] { return (object["data"] as? [String: Any]) ?? object }
            if let files = value as? [Any] { return ["files": files] }
            return nil
        }
        guard let body else {
            // Not JSON: the log text itself.
            let text = String(decoding: data, as: UTF8.self)
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            while lines.last?.isEmpty == true { lines.removeLast() }
            return Outcome(json: Self.data(["lines": lines]), text: lines.joined(separator: "\n"))
        }
        if let lines = body["lines"] as? [Any] {
            let text = lines.map { ($0 as? String) ?? (($0 as? [String: Any])?["line"] as? String) ?? "\($0)" }
            return Outcome(json: data, text: text.joined(separator: "\n"))
        }
        for key in ["content", "text", "logs", "log"] {
            if let text = body[key] as? String {
                return Outcome(json: data, text: text.hasSuffix("\n") ? String(text.dropLast()) : text)
            }
        }
        if let files = body["files"] as? [Any] {
            let rows: [String] = files.map { item in
                if let name = item as? String { return name }
                guard let file = item as? [String: Any] else { return "\(item)" }
                let name = (file["name"] ?? file["file"] ?? file["path"]).map { "\($0)" } ?? "?"
                let size = (file["size"] ?? file["bytes"]).map { "\($0)" } ?? ""
                let time = (file["modified_at"] ?? file["mtime"] ?? file["updated_at"] ?? file["created_at"]).map { "\($0)" } ?? ""
                return [name, size, time].filter { !$0.isEmpty }.joined(separator: "  ")
            }
            return Outcome(json: data, text: rows.isEmpty ? "no saved logs" : rows.joined(separator: "\n"))
        }
        return Outcome(json: data, text: String(decoding: data, as: UTF8.self))
    }
}
