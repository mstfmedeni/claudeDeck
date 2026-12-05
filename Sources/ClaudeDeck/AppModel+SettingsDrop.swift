import ClaudeDeckCore
import Foundation

/// `resources-apply.json` beside deck.json: Settings › Resources values someone else prepared for
/// the owner (a session he asked to change them). The running app keeps deck.json in memory and
/// writes it over any outside edit, so the values are dropped here instead: read at launch and
/// every half minute, merged into the current settings (only the keys it has), then the file is
/// removed and the change goes to the Activity Log. A file that doesn't decode is renamed
/// `.rejected` and left alone.
extension AppModel {
    var resourcesDropURL: URL { inboxURL.deletingLastPathComponent().appending(path: "resources-apply.json") }

    func startResourcesDropWatch() {
        Task { @MainActor [weak self] in
            while let self {
                self.applyResourcesDrop()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func applyResourcesDrop() {
        let url = resourcesDropURL
        guard let data = try? Data(contentsOf: url) else { return }
        guard let patch = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let current = try? JSONEncoder().encode(deck.settings.load),
              var merged = (try? JSONSerialization.jsonObject(with: current)) as? [String: Any] else {
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("rejected"))
            return
        }
        for (key, value) in patch where key != "version" { merged[key] = value }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let next = try? JSONDecoder().decode(LoadSettings.self, from: mergedData) else {
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("rejected"))
            return
        }
        try? FileManager.default.removeItem(at: url)
        mutate(userInitiated: false) { $0.settings.load = next }
        let keys = patch.keys.filter { $0 != "version" }.sorted().joined(separator: ", ")
        logAgent("ClaudeDeck", inbound: false, "Settings › Resources changed from resources-apply.json: \(keys)")
    }
}
