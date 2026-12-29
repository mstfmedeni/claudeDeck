import AppKit
import ClaudeDeckCore
import CoreGraphics

/// Posts the phone's trackpad and keyboard events (`RemoteMessage.input`) as system events, the
/// way a real trackpad and keyboard would. macOS lets an app do this only with the Accessibility
/// permission (post-event access): without it nothing is posted, the system prompt is shown once
/// per launch, and the phone is told (`inputStatus`).
@MainActor
final class RemoteInputInjector {
    static let shared = RemoteInputInjector()

    private let source = CGEventSource(stateID: .hidSystemState)
    private var held: Set<RemoteMouseButton> = []
    private var askedForAccess = false
    /// The last click, for double clicks made of two taps.
    private var lastClick: (button: RemoteMouseButton, at: Date, point: CGPoint, count: Int)?
    /// A button left down (the phone went away mid-drag) is let go after this long without input.
    private var releaseTask: Task<Void, Never>?

    /// Applies the events in order; false: the Mac may not post them (nothing was applied).
    func apply(_ events: [RemoteInput]) -> Bool {
        guard CGPreflightPostEventAccess() else {
            if !askedForAccess {
                askedForAccess = true
                _ = CGRequestPostEventAccess()
            }
            return false
        }
        for event in events { apply(event) }
        scheduleRelease()
        return true
    }

    private func apply(_ event: RemoteInput) {
        switch event {
        case .move(let dx, let dy): move(dx: dx, dy: dy)
        case .button(let button, let down): press(button, down: down, clickState: 1)
        case .click(let button, let count, let modifiers):
            if count > 1 {
                for state in 1...count { click(button, clickState: state, modifiers: modifiers) }
            } else {
                click(button, clickState: nextClickState(button), modifiers: modifiers)
            }
        case .scroll(let dx, let dy): scroll(dx: dx, dy: dy)
        case .text(let text): type(text)
        case .key(let key, let modifiers): press(key: key, modifiers: modifiers)
        }
    }

    // MARK: Pointer

    private var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func move(dx: Double, dy: Double) {
        let from = pointer
        let to = Self.clampToDisplays(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        let type: CGEventType = held.contains(.left) ? .leftMouseDragged : held.contains(.right) ? .rightMouseDragged : .mouseMoved
        let button: CGMouseButton = held.contains(.right) && !held.contains(.left) ? .right : .left
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.post(tap: .cghidEventTap)
    }

    /// Keeps the pointer on a screen: off every display, it stays at the edge of the one it was on.
    static func clampToDisplays(_ point: CGPoint, from: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success, count > 0 else { return point }
        let bounds = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        if bounds.contains(where: { $0.contains(point) }) { return point }
        let home = bounds.first(where: { $0.contains(from) }) ?? bounds[0]
        return CGPoint(x: min(max(point.x, home.minX), home.maxX - 1), y: min(max(point.y, home.minY), home.maxY - 1))
    }

    private func press(_ button: RemoteMouseButton, down: Bool, clickState: Int, modifiers: RemoteModifiers = []) {
        let type: CGEventType = switch (button, down) {
        case (.left, true): .leftMouseDown
        case (.left, false): .leftMouseUp
        case (.right, true): .rightMouseDown
        case (.right, false): .rightMouseUp
        }
        if down { held.insert(button) } else { held.remove(button) }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pointer,
                                  mouseButton: button == .left ? .left : .right) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        if !modifiers.isEmpty { event.flags = Self.flags(modifiers) }
        event.post(tap: .cghidEventTap)
    }

    private func click(_ button: RemoteMouseButton, clickState: Int, modifiers: RemoteModifiers) {
        press(button, down: true, clickState: clickState, modifiers: modifiers)
        press(button, down: false, clickState: clickState, modifiers: modifiers)
    }

    /// Two single clicks close together in time and place make a double click (then a triple).
    private func nextClickState(_ button: RemoteMouseButton) -> Int {
        let now = Date(), point = pointer
        var count = 1
        if let last = lastClick, last.button == button, now.timeIntervalSince(last.at) <= NSEvent.doubleClickInterval,
           hypot(point.x - last.point.x, point.y - last.point.y) < 6 {
            count = last.count % 3 + 1
        }
        lastClick = (button, now, point, count)
        return count
    }

    private func scroll(dx: Double, dy: Double) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        event.post(tap: .cghidEventTap)
    }

    private func scheduleRelease() {
        releaseTask?.cancel()
        guard !held.isEmpty else { return }
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            for button in self.held { self.press(button, down: false, clickState: 1) }
        }
    }

    // MARK: Keyboard

    /// Text as typed characters (any language), with newlines as Return.
    private func type(_ text: String) {
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { press(key: RemoteKey.return, modifiers: []) }
            var units = Array(String(line).utf16)
            while !units.isEmpty {
                // A keyboard event carries at most 20 UTF-16 units.
                let chunk = Array(units.prefix(20))
                units.removeFirst(chunk.count)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    private func press(key: String, modifiers: RemoteModifiers) {
        guard let code = RemoteKey.code(for: key) else {
            // A character with no key of its own (ğ, é…): typed, without the modifiers.
            if key.count == 1 { type(key) }
            return
        }
        var flags = Self.flags(modifiers)
        // Arrows and the navigation keys carry these, as from a real keyboard (some apps check).
        if (115...126).contains(code) || code == 117 { flags.insert(.maskSecondaryFn) }
        if (123...126).contains(code) { flags.insert(.maskNumericPad) }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    static func flags(_ modifiers: RemoteModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }
}
