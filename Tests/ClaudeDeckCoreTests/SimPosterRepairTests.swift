import Foundation
import Testing
@testable import ClaudeDeckCore

struct SimPosterRepairTests {
    @Test func removesOnlyConfigurationsWithoutDescriptorIdentifier() throws {
        let fm = FileManager.default
        let device = fm.temporaryDirectory.appendingPathComponent("poster-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: device) }
        let configs = SimPosterRepair.storeURL(deviceDirectory: device)
            .appendingPathComponent("61/Extensions/com.apple.ClockPoster.ClockPosterExtension/configurations", isDirectory: true)
        let good = configs.appendingPathComponent("GOOD"), bad = configs.appendingPathComponent("BAD")
        for dir in [good, bad] {
            try fm.createDirectory(at: dir.appendingPathComponent("versions/1"), withIntermediateDirectories: true)
            try Data("PRPosterRoleAmbient".utf8).write(to: dir.appendingPathComponent("com.apple.posterkit.role.identifier"))
        }
        try Data("default".utf8).write(to: good.appendingPathComponent(SimPosterRepair.descriptorFile))

        #expect(SimPosterRepair.brokenConfigurations(store: SimPosterRepair.storeURL(deviceDirectory: device)).map(\.lastPathComponent) == ["BAD"])
        #expect(SimPosterRepair.repair(deviceDirectory: device) == 1)
        #expect(fm.fileExists(atPath: good.path))
        #expect(!fm.fileExists(atPath: bad.path))
        #expect(SimPosterRepair.repair(deviceDirectory: device) == 0)
    }

    @Test func missingStoreIsNoOp() {
        let device = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
        #expect(SimPosterRepair.repair(deviceDirectory: device) == 0)
    }
}
