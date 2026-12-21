import XCTest
@testable import ClaudeDeckCore

final class RemoteSettingsTests: XCTestCase {
    /// Every stored DeckSettings field is on the phone or named as Mac-only.
    func testEveryDeckSettingIsClassified() {
        let fields = Set(Mirror(reflecting: DeckSettings()).children.compactMap(\.label))
        let classified = RemoteSettingsCoverage.phoneFields.union(RemoteSettingsCoverage.macOnlyFields)
        XCTAssertEqual(fields.subtracting(classified), [], "New DeckSettings fields need a phone row or a Mac-only entry")
        XCTAssertEqual(classified.subtracting(fields), [], "Coverage lists name fields DeckSettings no longer has")
        XCTAssertTrue(RemoteSettingsCoverage.phoneFields.isDisjoint(with: RemoteSettingsCoverage.macOnlyFields))
    }

    func testMessagesRoundTrip() throws {
        let form = RemoteSettingsForm(categories: [
            RemoteSettingsCategory(id: "general", title: "General", symbol: "gearshape", tint: "gray", sections: [
                RemoteSettingsGroup(title: "Appearance", footer: "f", items: [
                    RemoteSettingItem(id: "a", title: "T", control: .toggle(true)),
                    RemoteSettingItem(id: "b", title: "S", caption: "c", control: .stepper(value: 2, min: 0, max: 5, step: 1), enabled: false),
                    RemoteSettingItem(id: "c", title: "C", control: .choice(selected: "1", options: [.init(id: "0", title: "x"), .init(id: "1", title: "y")])),
                    RemoteSettingItem(id: "d", title: "X", control: .text("hi", placeholder: nil)),
                    RemoteSettingItem(id: "e", title: "N", control: .number(4, placeholder: "p")),
                    RemoteSettingItem(id: "f", title: "I", control: .info("v")),
                    RemoteSettingItem(id: "g", title: "A", control: .action(destructive: true, confirm: "sure")),
                    RemoteSettingItem(id: "h", title: "note", control: .note),
                ]),
            ]),
        ])
        for message in [RemoteMessage.settingsRequest, .settingsForm(form, error: "e"), .setSetting(key: "a", value: .bool(false)),
                        .setSetting(key: "b", value: .number(3)), .setSetting(key: "c", value: .string("0")), .setSetting(key: "g", value: .action)] {
            let data = try JSONEncoder().encode(message)
            XCTAssertEqual(try JSONDecoder().decode(RemoteMessage.self, from: data), message)
        }
        XCTAssertEqual(form.items.count, 8)
        var patched = form
        patched.apply("a", .bool(false))
        patched.apply("b", .number(9))
        patched.apply("c", .string("0"))
        patched.apply("f", .string("ignored"))
        XCTAssertEqual(patched.items[0].control, .toggle(false))
        XCTAssertEqual(patched.items[1].control, .stepper(value: 5, min: 0, max: 5, step: 1))
        XCTAssertEqual(patched.items[2].control, .choice(selected: "0", options: [.init(id: "0", title: "x"), .init(id: "1", title: "y")]))
        XCTAssertEqual(patched.items[5].control, .info("v"))
    }
}
