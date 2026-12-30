import Foundation
import Testing
@testable import ClaudeDeckCore

struct RemoteInputTests {
    @Test func aLitRowModifierClearsWhenTheMacKeyboardOpens() {
        var latch = TouchpadModifierLatch()
        latch.row = [.command]
        latch.keyboardToggled()
        // The row's ⌘ is hidden now: the next "q" must not reach the Mac as ⌘Q.
        #expect(latch.take() == [])
    }

    @Test func theMacKeyboardsLitModifiersReachAClick() {
        var latch = TouchpadModifierLatch()
        #expect(latch.take(keyboard: [.command]) == [.command])
        latch.row = [.option]
        #expect(latch.take(keyboard: [.command], holding: [.shift]) == [.command, .option, .shift])
        #expect(latch.row == [])
    }

    @Test func messagesSurviveTheWire() throws {
        let events: [RemoteInput] = [
            .move(dx: 3, dy: -4), .button(.left, down: true), .click(.right, count: 1),
            .click(.left, count: 1, modifiers: [.command]), .scroll(dx: 0, dy: 12), .text("Merhaba ğüşiöç"), .key("c", modifiers: [.command, .shift]),
        ]
        let frame = try RemoteMessage.input(events).frame()
        guard case .input(let decoded)? = try RemoteMessage.decode(frame) else {
            Issue.record("not an input message"); return
        }
        #expect(decoded == events)
    }

    @Test func clampingKeepsNumbersAndTextInRange() {
        #expect(RemoteInput.move(dx: 1e9, dy: -.infinity).clamped == .move(dx: RemoteInput.maxDelta, dy: 0))
        #expect(RemoteInput.click(.left, count: 9).clamped == .click(.left, count: 3))
        #expect(RemoteInput.click(.left, count: 0).clamped == .click(.left, count: 1))
        #expect(RemoteInput.click(.left, count: 1, modifiers: .shift).clamped == .click(.left, count: 1, modifiers: .shift))
        guard case .text(let text) = RemoteInput.text(String(repeating: "a", count: 5000)).clamped else {
            Issue.record("not text"); return
        }
        #expect(text.count == RemoteInput.maxText)
    }

    @Test func keyCodesFollowTheANSILayout() {
        #expect(RemoteKey.code(for: RemoteKey.return) == 36)
        #expect(RemoteKey.code(for: RemoteKey.left) == 123)
        #expect(RemoteKey.code(for: "c") == 8)
        #expect(RemoteKey.code(for: "C") == 8)
        #expect(RemoteKey.code(for: " ") == 49)
        #expect(RemoteKey.code(for: "f5") == 96)
        #expect(RemoteKey.code(for: "ğ") == nil)
        #expect(RemoteKey.code(for: "nonsense") == nil)
    }

    @Test func keysymsFromTheMacKeyboardBecomeKeys() {
        typealias K = TerminalKeys.Keysym
        #expect(RemoteKey.name(forKeysym: K.returnKey) == RemoteKey.return)
        #expect(RemoteKey.name(forKeysym: K.backSpace) == RemoteKey.delete)
        #expect(RemoteKey.name(forKeysym: K.function(12)) == "f12")
        #expect(RemoteKey.name(forKeysym: 0x61) == "a")
        #expect(RemoteKey.name(forKeysym: 0xfe03) == nil)
        // Every name it gives has a key code.
        for keysym in [K.tab, K.escape, K.up, K.pageDown, K.forwardDelete, K.function(1), 0x20, 0x2f] {
            #expect(RemoteKey.name(forKeysym: keysym).flatMap(RemoteKey.code(for:)) != nil)
        }
    }

    @Test func theHostAdvertisesInput() {
        #expect(RemoteSnapshot.Feature.all.contains(RemoteSnapshot.Feature.input))
    }
}
