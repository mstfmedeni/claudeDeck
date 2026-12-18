import Foundation

// iOS 27.2 simulators can end up with a PosterBoard configuration (usually a StandBy clock,
// role PRPosterRoleAmbient) whose `com.apple.posterkit.provider.descriptor.identifier` file is
// missing. PosterBoard then traps on start in -[PRPosterDescriptor _initWithPath:] ("descriptors
// must have descriptorIdentifiers"), launchd restarts it, and every crash pops a macOS
// "PosterBoard quit unexpectedly" dialog. Only devices that keep simslim's `widgets` category run
// PosterBoard, so slimming doesn't cause it but makes no difference to it either. `sim acquire`
// removes such configurations before it boots a held device; PosterBoard recreates the defaults.

public enum SimPosterRepair {
    static let descriptorFile = "com.apple.posterkit.provider.descriptor.identifier"

    /// `<device>/data/Library/Application Support/PRBPosterExtensionDataStore`.
    public static func storeURL(deviceDirectory: URL) -> URL {
        deviceDirectory.appendingPathComponent("data/Library/Application Support/PRBPosterExtensionDataStore", isDirectory: true)
    }

    public static func deviceDirectory(udid: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices", isDirectory: true)
            .appendingPathComponent(udid, isDirectory: true)
    }

    /// Configurations without a descriptor identifier:
    /// `<store>/<schema>/Extensions/<extension>/configurations/<uuid>`.
    public static func brokenConfigurations(store: URL) -> [URL] {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        var broken: [URL] = []
        for schema in children(store) {
            for ext in children(schema.appendingPathComponent("Extensions", isDirectory: true)) {
                for config in children(ext.appendingPathComponent("configurations", isDirectory: true))
                where !fm.fileExists(atPath: config.appendingPathComponent(descriptorFile).path) {
                    broken.append(config)
                }
            }
        }
        return broken.sorted { $0.path < $1.path }
    }

    /// Removes the broken configurations of one device; returns how many it removed.
    @discardableResult
    public static func repair(deviceDirectory: URL) -> Int {
        brokenConfigurations(store: storeURL(deviceDirectory: deviceDirectory))
            .filter { (try? FileManager.default.removeItem(at: $0)) != nil }
            .count
    }
}
