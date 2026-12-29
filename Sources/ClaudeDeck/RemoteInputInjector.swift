import AppKit
import ClaudeDeckCore
import CoreGraphics

/// Posts the phone's trackpad and keyboard events (`RemoteMessage.input`) as system events, the
/// way a real trackpad and keyboard would. macOS lets an app do this only with the Accessibility
/// permission (post-event access): without it nothing is posted, the system prompt is shown once
/// per launch, and the phone is told (`inputStatus`).
///
/// Everything runs on a queue of its own, not the main thread: a busy UI never holds the pointer
/// back.
final class RemoteInputInjector: @unchecked Sendable {
    static let shared = RemoteInputInjector()

    private let queue = DispatchQueue(label: "ClaudeDeck.remote-input", qos: .userInteractive)
    private let source = CGEventSource(stateID: .hidSystemState)
    private var held: Set<RemoteMouseButton> = []
    private var askedForAccess = false
    /// The last click, for double clicks made of two taps.
    private var lastClick: (button: RemoteMouseButton, at: Date, point: CGPoint, count: Int)?
    private let doubleClickInterval = NSEvent.doubleClickInterval
    /// Where the last move put the pointer. The next move starts there while the system may not
    /// have caught up yet, so no motion is lost between quick batches.
    private var lastTarget: (point: CGPoint, at: Date)?
    /// A button left down (the phone went away mid-drag) is let go after this long without input.
    private var release: DispatchWorkItem?

    /// Applies the events in order on the input queue; `reply(false)`: the Mac may not post them
    /// (nothing was applied).
    func apply(_ events: [RemoteInput], reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { reply(self.apply(events)) }
    }

    private func apply(_ events: [RemoteInput]) -> Bool {
        guard CGPreflightPostEventAccess() else {
            if !askedForAccess {
                askedForAccess = true
                DispatchQueue.main.async { _ = CGRequestPostEventAccess() }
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

    /// Where a move starts: the last target if it is recent and the pointer hasn't been moved
    /// elsewhere (a real mouse) since; else where the pointer is.
    private var moveOrigin: CGPoint {
        let now = pointer
        guard let last = lastTarget, Date().timeIntervalSince(last.at) < 0.25,
              hypot(now.x - last.point.x, now.y - last.point.y) < 40 else { return now }
        return last.point
    }

    private func move(dx: Double, dy: Double) {
        let from = moveOrigin
        let to = Self.clampToDisplays(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        let type: CGEventType = held.contains(.left) ? .leftMouseDragged : held.contains(.right) ? .rightMouseDragged : .mouseMoved
        let button: CGMouseButton = held.contains(.right) && !held.contains(.left) ? .right : .left
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.post(tap: .cghidEventTap)
        lastTarget = (to, Date())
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
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: moveOrigin,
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
        let now = Date(), point = moveOrigin
        var count = 1
        if let last = lastClick, last.button == button, now.timeIntervalSince(last.at) <= doubleClickInterval,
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
        release?.cancel()
        release = nil
        guard !held.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for button in self.held { self.press(button, down: false, clickState: 1) }
        }
        release = item
        queue.asyncAfter(deadline: .now() + 4, execute: item)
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
