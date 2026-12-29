import ScreenSharingKit
import SwiftUI
import UIKit

// The phone as the Mac's trackpad and keyboard, with no picture (hosts with `Feature.input`).
// Events go on the paired ClaudeDeck connection (`RemoteStore.sendInput`), so this works wherever
// the app reaches the Mac: same network, Tailscale or in-app Tailscale, with no macOS login and
// no Screen Sharing setting. The Mac posts them as system events once ClaudeDeck has the
// Accessibility permission there (`inputStatus`).
//
// Gestures: one finger moves the pointer, a tap clicks, two fingers scroll, a two-finger tap is a
// right click, touch-and-hold then move drags, three fingers swipe up for Mission Control and
// sideways between spaces. Below the surface: left and right buttons, sticky ⌘⌥⌃⇧, the common
// keys and shortcuts, and the keyboard (the system one or ClaudeDeck's Mac keyboard).

enum TouchpadDefaults {
    static let speedKey = "touchpad.speed"
    static let scrollSpeedKey = "touchpad.scrollSpeed"
    static let keyboardKey = "touchpad.keyboard"
    /// How far ClaudeDeck's keyboard sits above the bottom edge (points).
    static let keyboardLiftKey = "touchpad.keyboardLift"
}

/// Collects pointer moves and scrolls into one message per frame, so a fast finger costs ~60
/// small frames a second, not one per touch event.
@MainActor
final class TouchpadSender: NSObject {
    weak var store: RemoteStore?
    private var pending: [RemoteInput] = []
    private var move = CGVector.zero
    private var scroll = CGVector.zero
    /// Motion goes out once per screen refresh, in step with the finger; the link stops after a
    /// few still frames.
    private var link: CADisplayLink?
    private var idleFrames = 0

    func add(_ event: RemoteInput) {
        flushMotion()
        pending.append(event)
        flush()
    }

    func move(dx: CGFloat, dy: CGFloat) {
        move.dx += dx; move.dy += dy
        startLink()
    }

    func scroll(dx: CGFloat, dy: CGFloat) {
        scroll.dx += dx; scroll.dy += dy
        startLink()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func startLink() {
        idleFrames = 0
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        flushMotion()
        if pending.isEmpty {
            idleFrames += 1
            if idleFrames > 30 { stop() }
        } else {
            idleFrames = 0
            flush()
        }
    }

    /// Whole points go now; the rest waits for the next frame (slow, precise moves add up).
    private func flushMotion() {
        let mx = move.dx.rounded(.towardZero), my = move.dy.rounded(.towardZero)
        if mx != 0 || my != 0 {
            pending.append(.move(dx: mx, dy: my))
            move.dx -= mx; move.dy -= my
        }
        let sx = scroll.dx.rounded(.towardZero), sy = scroll.dy.rounded(.towardZero)
        if sx != 0 || sy != 0 {
            pending.append(.scroll(dx: sx, dy: sy))
            scroll.dx -= sx; scroll.dy -= sy
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        store?.sendInput(pending)
        pending.removeAll()
    }
}

struct TouchpadScreen: View {
    @Environment(RemoteStore.self) private var store
    @AppStorage(TouchpadDefaults.speedKey) private var speed = 1.6
    @AppStorage(TouchpadDefaults.scrollSpeedKey) private var scrollSpeed = 1.0
    @AppStorage(TouchpadDefaults.keyboardKey) private var keyboard = TerminalKeyboardChoice.claudeDeck
    @State private var sender = TouchpadSender()
    @State private var modifiers: RemoteModifiers = []
    @State private var typing = false
    @State private var dragging = false
    @State private var showsSettings = false
    @State private var touched = false
    @State private var debugOffline = false
    @AppStorage(TouchpadDefaults.keyboardLiftKey) private var keyboardLift = 0.0
    /// ClaudeDeck's keyboard lives in the layout (not as a text view's input view), so it can sit
    /// higher than the bottom edge; the system keyboard comes with the hidden text view's focus.
    @State private var macKeys = HostKeyboardModel()
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            if let preview = store.debugTouchpadPreview {
                pad(previewLocked: !preview)
            } else if store.connection != .connected, store.snapshot == nil {
                ContentUnavailableView("Not Connected", systemImage: "wifi.slash",
                                       description: Text("The touchpad works once the app reaches your Mac."))
            } else if !store.supportsInput {
                ContentUnavailableView("Update ClaudeDeck on the Mac", systemImage: "arrow.down.circle",
                                       description: Text("This Mac's ClaudeDeck doesn't take touchpad and keyboard input yet."))
            } else {
                pad(previewLocked: false)
            }
        }
        .navigationTitle("Touchpad")
        .navigationBarTitleDisplayMode(.inline)
        // Landscape phone with a keyboard up: every point of height goes to the pad.
        .toolbar(squeezed ? .hidden : .automatic, for: .navigationBar)
        // ClaudeDeck's keyboard takes the tab bar's place, as the system keyboard covers it.
        .toolbar(macTyping ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel(Text("Touchpad Settings"))
            }
        }
        .sheet(isPresented: $showsSettings) { TouchpadSettings(speed: $speed, scrollSpeed: $scrollSpeed, keyboard: $keyboard) }
        .onAppear {
            sender.store = store
            macKeys.onKey = { event in if let input = KeyCaptureView.input(for: event) { typed(input) } }
            // A screen sharing session blanks the Mac's own display; the touchpad is for using the
            // Mac while looking at it, so it never keeps one open.
            if ScreenSharingStore.shared.hasSession { ScreenSharingStore.shared.disconnect() }
        }
        .onChange(of: typing) { _, on in syncFocus(typing: on) }
        .onChange(of: keyboard) { _, _ in syncFocus(typing: typing) }
        .onDisappear { typing = false; sender.stop() }
        .onChange(of: store.debugTouchpadState) { _, state in
            guard let state else { return }
            store.debugTouchpadState = nil
            switch state {
            case "settings": showsSettings = true
            case "type": typing = true
            case "cmd": modifiers = [.command]
            case "drag": dragging = true; touched = true
            case "offline": debugOffline = true
            case "kb:system": keyboard = .system
            case "kb:mac": keyboard = .claudeDeck
            case let lift where lift.hasPrefix("lift:"):
                keyboardLift = Double(lift.dropFirst(5)) ?? 0
            default: showsSettings = false; typing = false; modifiers = []; dragging = false; debugOffline = false
            }
        }
    }

    /// A landscape phone with a keyboard up: little height left for the pad.
    private var squeezed: Bool { typing && verticalSizeClass == .compact }

    private func pad(previewLocked: Bool) -> some View {
        let locked = store.inputAllowed == false || previewLocked
        let offline = (store.connection != .connected && store.debugTouchpadPreview == nil) || debugOffline
        let roomForButtons = !squeezed
        // Controls that would do nothing on the Mac look it (the pad stays live: a touch asks again).
        let dimmed = locked || offline
        return VStack(spacing: 10) {
            TrackpadSurface(sender: sender, speed: speed, scrollSpeed: scrollSpeed, dragging: $dragging, touched: $touched, modifiers: $modifiers)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(dragging ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: dragging ? 2 : 1)
                }
                // Status inside the pad, so its frame never moves under the finger.
                .overlay { padStatus(locked: locked, offline: offline).allowsHitTesting(false) }
                .animation(.easeInOut(duration: 0.25), value: locked)
                .animation(.easeInOut(duration: 0.25), value: offline)
                .animation(.easeInOut(duration: 0.25), value: touched)
                .animation(.easeInOut(duration: 0.2), value: dragging)
                .accessibilityLabel(Text("Touchpad"))
                .accessibilityHint(Text("Move one finger to move the pointer, tap to click, use two fingers to scroll."))
            if roomForButtons {
                HStack(spacing: 10) {
                    clickButton(.left, title: "Click")
                    clickButton(.right, title: "Right Click")
                }
                .frame(height: 52)
                .opacity(dimmed ? 0.6 : 1)
                .disabled(offline)
            }
            TouchpadKeysBar(modifiers: $modifiers, typing: $typing, keyboard: keyboard) { key in
                sender.add(.key(key, modifiers: modifiers))
                modifiers = []
            } shortcut: { key, held in
                sender.add(.key(key, modifiers: held))
            }
            // Dimmed but live: the keyboard toggle and ⌘⌥⌃⇧ must still close and clear offline.
            .opacity(dimmed ? 0.6 : 1)
            // Takes the keyboard's typing (hidden; focus shows the keyboard).
            KeyCapture(typing: $typing, keyboard: keyboard) { typed($0) }
                .frame(width: 1, height: 1)
                .opacity(0.01)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if macTyping {
                MacKeyboardDock(model: macKeys, lift: $keyboardLift, roomy: verticalSizeClass != .compact)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.snappy(duration: 0.28), value: macTyping)
    }

    private var macTyping: Bool { typing && keyboard == .claudeDeck }

    /// The hidden text view holds focus only for the system keyboard.
    private func syncFocus(typing on: Bool) {
        guard let view = KeyCaptureView.current else { return }
        let wantsFocus = on && keyboard == .system
        if wantsFocus, !view.isFirstResponder { if !view.becomeFirstResponder() { typing = false } }
        if !wantsFocus, view.isFirstResponder { _ = view.resignFirstResponder() }
    }

    /// A typed key or text, with the lit ⌘⌥⌃⇧ (then cleared).
    private func typed(_ event: RemoteInput) {
        if case .text(let text) = event, !modifiers.subtracting(.shift).isEmpty, text.count == 1 {
            sender.add(.key(text, modifiers: modifiers))
        } else if case .key(let key, let held) = event {
            sender.add(.key(key, modifiers: held.union(modifiers)))
        } else {
            sender.add(event)
        }
        modifiers = []
    }

    /// What the pad says: the lost connection or the permission first, else the drag note, else
    /// the gestures until the first one done.
    @ViewBuilder
    private func padStatus(locked: Bool, offline: Bool) -> some View {
        if offline {
            statusText {
                Label("Reconnecting to the Mac…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.medium))
            }
        } else if locked {
            statusText {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
                    Text("Allow ClaudeDeck on the Mac").font(.subheadline.weight(.semibold))
                    Text("On the Mac: System Settings › Privacy & Security › Accessibility › turn on ClaudeDeck. Then touch the pad again.")
                        .font(.footnote).foregroundStyle(Color.primary.opacity(0.8))
                }
            }
        } else if dragging {
            hint("Dragging · lift to drop")
        } else if !touched {
            hint("Tap to click · two fingers to scroll · hold to drag")
        }
    }

    private func statusText(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            // The pad can't scroll (touches belong to it): the largest sizes shrink to fit.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .minimumScaleFactor(0.6)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.primary.opacity(0.7))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.opacity)
    }

    private func clickButton(_ button: RemoteMouseButton, title: LocalizedStringKey) -> some View {
        Button {
            sender.add(.click(button, count: 1, modifiers: modifiers))
            modifiers = []
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(QuickKeyPressStyle())
        .foregroundStyle(.primary)
    }
}

/// The iPad sidebar's row, under Mac Screen.
struct TouchpadRow: View {
    var body: some View {
        Label("Touchpad", systemImage: "rectangle.and.hand.point.up.left")
            .listFont(.body)
            .tag(MacScreen.touchpad)
    }
}

// MARK: - Surface

private struct TrackpadSurface: UIViewRepresentable {
    let sender: TouchpadSender
    let speed: Double
    let scrollSpeed: Double
    @Binding var dragging: Bool
    @Binding var touched: Bool
    @Binding var modifiers: RemoteModifiers

    func makeUIView(context: Context) -> TrackpadView {
        let view = TrackpadView()
        view.sender = sender
        return view
    }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.speed = speed
        view.scrollSpeed = scrollSpeed
        view.onDragging = { dragging = $0 }
        view.onTouch = { if !touched { touched = true } }
        view.clickModifiers = {
            let held = modifiers
            if !held.isEmpty { modifiers = [] }
            return held
        }
    }
}

/// The gesture surface. UIKit recognizers: their failure rules (a hold that turns into a drag, a
/// tap that isn't a pan) are what make it feel like a trackpad.
final class TrackpadView: UIView, UIGestureRecognizerDelegate {
    weak var sender: TouchpadSender?
    var speed = 1.6
    var scrollSpeed = 1.0
    var onDragging: ((Bool) -> Void)?
    var onTouch: (() -> Void)?
    /// The lit ⌘⌥⌃⇧ for a tap's click (and then cleared).
    var clickModifiers: (() -> RemoteModifiers)?
    /// While dragging, a still finger still tells the Mac the button is held (it lets go after 4 s
    /// without input).
    private var dragKeepAlive: Timer?

    private var lastPan = CGPoint.zero
    private var lastScroll = CGPoint.zero
    private var lastHold = CGPoint.zero
    private var swiped = false
    private var momentum: CADisplayLink?
    private var velocity = CGPoint.zero
    private var smoothedSpeed: CGFloat = 0
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear

        let move = UIPanGestureRecognizer(target: self, action: #selector(pointerPan(_:)))
        move.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrollPan(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(swipePan(_:)))
        swipe.minimumNumberOfTouches = 3
        let tap = UITapGestureRecognizer(target: self, action: #selector(leftTap(_:)))
        let rightTap = UITapGestureRecognizer(target: self, action: #selector(rightTap(_:)))
        rightTap.numberOfTouchesRequired = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdPress(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 8
        move.require(toFail: hold)
        for recognizer in [move, scroll, swipe, tap, rightTap, hold] { addGestureRecognizer(recognizer) }
        haptic.prepare()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Faster finger, farther pointer (like macOS's own acceleration), from the pan's speed.
    /// The pan's velocity jumps from one report to the next; smoothed, the pointer speeds up and
    /// slows down evenly instead of stuttering.
    private func gain(_ velocity: CGPoint) -> CGFloat {
        smoothedSpeed += (hypot(velocity.x, velocity.y) - smoothedSpeed) * 0.35
        return CGFloat(speed) * (0.8 + min(smoothedSpeed / 900, 2.2))
    }

    @objc private func pointerPan(_ pan: UIPanGestureRecognizer) {
        let point = pan.translation(in: self)
        if pan.state == .began { lastPan = .zero; smoothedSpeed = 0; stopMomentum() }
        if pan.state == .ended { onTouch?() }
        let gain = gain(pan.velocity(in: self))
        sender?.move(dx: (point.x - lastPan.x) * gain, dy: (point.y - lastPan.y) * gain)
        lastPan = point
    }

    @objc private func scrollPan(_ pan: UIPanGestureRecognizer) {
        let point = pan.translation(in: self)
        switch pan.state {
        case .began:
            lastScroll = .zero
            stopMomentum()
        case .changed:
            let factor = CGFloat(scrollSpeed) * 1.4
            sender?.scroll(dx: (point.x - lastScroll.x) * factor, dy: (point.y - lastScroll.y) * factor)
            lastScroll = point
        case .ended:
            onTouch?()
            startMomentum(pan.velocity(in: self))
        default: break
        }
    }

    @objc private func swipePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began: swiped = false
        case .changed:
            guard !swiped else { return }
            let point = pan.translation(in: self)
            guard max(abs(point.x), abs(point.y)) > 60 else { return }
            swiped = true
            haptic.impactOccurred()
            // Mission Control, App Exposé, and the spaces left and right (⌃ + arrow).
            let key = abs(point.y) > abs(point.x) ? (point.y < 0 ? RemoteKey.up : RemoteKey.down) : (point.x < 0 ? RemoteKey.right : RemoteKey.left)
            sender?.add(.key(key, modifiers: .control))
        default: break
        }
    }

    @objc private func leftTap(_ tap: UITapGestureRecognizer) {
        onTouch?()
        stopMomentum()
        haptic.impactOccurred(intensity: 0.7)
        sender?.add(.click(.left, count: 1, modifiers: clickModifiers?() ?? []))
    }

    @objc private func rightTap(_ tap: UITapGestureRecognizer) {
        onTouch?()
        stopMomentum()
        haptic.impactOccurred(intensity: 0.9)
        sender?.add(.click(.right, count: 1, modifiers: clickModifiers?() ?? []))
    }

    @objc private func holdPress(_ hold: UILongPressGestureRecognizer) {
        let point = hold.location(in: self)
        switch hold.state {
        case .began:
            lastHold = point
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            sender?.add(.button(.left, down: true))
            onDragging?(true)
            dragKeepAlive = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sender?.add(.move(dx: 0, dy: 0)) }
            }
        case .changed:
            let gain = CGFloat(speed) * 1.2
            sender?.move(dx: (point.x - lastHold.x) * gain, dy: (point.y - lastHold.y) * gain)
            lastHold = point
        case .ended, .cancelled, .failed:
            if hold.state == .ended { onTouch?() }
            dragKeepAlive?.invalidate()
            dragKeepAlive = nil
            sender?.add(.button(.left, down: false))
            onDragging?(false)
        default: break
        }
    }

    // MARK: Momentum scrolling

    private func startMomentum(_ velocity: CGPoint) {
        guard hypot(velocity.x, velocity.y) > 250 else { return }
        self.velocity = CGPoint(x: velocity.x * CGFloat(scrollSpeed) * 1.4, y: velocity.y * CGFloat(scrollSpeed) * 1.4)
        let link = CADisplayLink(target: self, selector: #selector(momentumStep(_:)))
        link.add(to: .main, forMode: .common)
        momentum = link
    }

    @objc private func momentumStep(_ link: CADisplayLink) {
        let dt = CGFloat(link.targetTimestamp - link.timestamp)
        sender?.scroll(dx: velocity.x * dt, dy: velocity.y * dt)
        velocity.x *= 0.93
        velocity.y *= 0.93
        if hypot(velocity.x, velocity.y) < 30 { stopMomentum() }
    }

    private func stopMomentum() {
        momentum?.invalidate()
        momentum = nil
    }


    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            stopMomentum()
            dragKeepAlive?.invalidate()
            dragKeepAlive = nil
        }
    }
}

// MARK: - Keys

/// Sticky ⌘⌥⌃⇧ (the next key gets them), the keyboard button, and the keys and shortcuts the
/// on-screen keyboards make awkward.
private struct TouchpadKeysBar: View {
    @Binding var modifiers: RemoteModifiers
    @Binding var typing: Bool
    let keyboard: TerminalKeyboardChoice
    let send: (String) -> Void
    let shortcut: (String, RemoteModifiers) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button { typing.toggle() } label: {
                Image(systemName: typing ? "keyboard.chevron.compact.down" : "keyboard")
                    .frame(width: 44, height: 34)
                    .background(typing ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(typing ? Color.white : Color.primary)
                    .frame(height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(typing ? "Hide Keyboard" : "Show Keyboard"))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // The Mac keyboard has these itself (with its own ⌘⌥⌃⇧): only the rest then.
                    if !(typing && keyboard == .claudeDeck) {
                        sticky("command", .command, label: "Command Key")
                        sticky("option", .option, label: "Option Key")
                        sticky("control", .control, label: "Control Key")
                        sticky("shift", .shift, label: "Shift Key")
                        key("esc", RemoteKey.escape, label: "Escape")
                        key("tab", RemoteKey.tab, label: "Tab")
                        icon("delete.left", RemoteKey.delete, label: "Delete")
                    }
                    icon("return", RemoteKey.return, label: "Return")
                    icon("arrow.left", RemoteKey.left, label: "Left Arrow")
                    icon("arrow.up", RemoteKey.up, label: "Up Arrow")
                    icon("arrow.down", RemoteKey.down, label: "Down Arrow")
                    icon("arrow.right", RemoteKey.right, label: "Right Arrow")
                    combo("⌘Tab", RemoteKey.tab, .command, label: "Switch Apps")
                    combo("⌘Space", RemoteKey.space, .command, label: "Spotlight")
                    combo("⌘W", "w", .command, label: "Close Window")
                    // Apart from ⌘W: quitting by a slip costs the most.
                    combo("⌘Q", "q", .command, label: "Quit App").padding(.leading, 18)
                }
                .padding(.horizontal, 8)
            }
        }
        .font(.system(.subheadline, design: .rounded, weight: .medium))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .buttonStyle(QuickKeyPressStyle())
        .frame(height: 44)
    }

    private func sticky(_ symbol: String, _ modifier: RemoteModifiers, label: LocalizedStringKey) -> some View {
        let on = modifiers.contains(modifier)
        return Button {
            if on { modifiers.remove(modifier) } else { modifiers.insert(modifier) }
        } label: { cap(Image(systemName: symbol), on: on) }
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func key(_ title: String, _ key: String, label: LocalizedStringKey) -> some View {
        Button { send(key) } label: { cap(Text(verbatim: title), on: false) }
            .accessibilityLabel(Text(label))
    }

    private func icon(_ name: String, _ key: String, label: LocalizedStringKey) -> some View {
        Button { send(key) } label: { cap(Image(systemName: name), on: false) }
            .accessibilityLabel(Text(label))
    }

    private func combo(_ title: String, _ key: String, _ held: RemoteModifiers, label: LocalizedStringKey) -> some View {
        Button { shortcut(key, held) } label: { cap(Text(verbatim: title), on: false) }
            .accessibilityLabel(Text(label))
    }

    private func cap(_ face: some View, on: Bool) -> some View {
        face
            .padding(.horizontal, 10)
            .frame(minWidth: 38, minHeight: 34)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(on ? Color.accentColor : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            // The cap is drawn 34 pt high; the finger gets the row's full 44.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// An invisible view that holds the keyboard while typing: the system keyboard's characters as
/// text (any language, dictation too), or ClaudeDeck's Mac keyboard as keys with modifiers.
private struct KeyCapture: UIViewRepresentable {
    @Binding var typing: Bool
    let keyboard: TerminalKeyboardChoice
    let onEvent: (RemoteInput) -> Void

    func makeUIView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        KeyCaptureView.current = view
        return view
    }

    func updateUIView(_ view: KeyCaptureView, context: Context) {
        view.onEvent = onEvent
        view.onResign = { if typing, keyboard == .system { typing = false } }
        // UIKit gives the keyboard back by itself (after a sheet closes): the button follows.
        view.onFocus = { if !typing, keyboard == .system { typing = true } }
    }
}

final class KeyCaptureView: UIView, UIKeyInput {
    /// The one on screen: the keyboard button shows and hides its keyboard (a binding change
    /// alone didn't reach `updateUIView`).
    static weak var current: KeyCaptureView?
    var onEvent: ((RemoteInput) -> Void)?
    var onResign: (() -> Void)?
    var onFocus: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    // Plain typing: no corrections, capitals or smart punctuation the Mac didn't ask for.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default

    func insertText(_ text: String) {
        if text == "\n" { onEvent?(.key(RemoteKey.return, modifiers: [])) } else { onEvent?(.text(text)) }
    }

    func deleteBackward() { onEvent?(.key(RemoteKey.delete, modifiers: [])) }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onResign?() }
        return resigned
    }

    /// A key from ClaudeDeck's (the Mac) keyboard as an input event.
    static func input(for event: HostKeyEvent) -> RemoteInput? {
        var held: RemoteModifiers = []
        if event.command { held.insert(.command) }
        if event.option { held.insert(.option) }
        if event.control { held.insert(.control) }
        if event.shift { held.insert(.shift) }
        switch event.kind {
        case .text(let text):
            return held.subtracting(.shift).isEmpty ? .text(text) : .key(text, modifiers: held)
        case .keysym(let keysym):
            return RemoteKey.name(forKeysym: keysym).map { .key($0, modifiers: held) }
        }
    }
}

// MARK: - ClaudeDeck's keyboard

/// The Mac keyboard (as in Mac Screen) at the bottom of the touchpad, with a handle on top that
/// raises it off the bottom edge; the height is kept. No handle in compact height (landscape
/// phone): there every point goes to the pad.
private struct MacKeyboardDock: View {
    let model: HostKeyboardModel
    @Binding var lift: Double
    let roomy: Bool
    @State private var dragStart: Double?
    private static let background = Color(white: 0.08)
    /// Small phones barely lift (the pad needs the room); tall screens up to 200 pt.
    private static var maxLift: Double {
        let height = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.max() ?? 800
        return min(200, max(0, (Double(height) - 600) * 0.6)).rounded()
    }
    private var compact: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    var body: some View {
        VStack(spacing: 0) {
            if roomy { handle }
            HostKeyboardView(model: model, compact: compact)
                .frame(height: HostKeyboardView.height(compact: compact))
            if roomy { Self.background.frame(height: min(max(lift, 0), Self.maxLift)) }
        }
        .background(Self.background.ignoresSafeArea(edges: .bottom))
        .environment(\.colorScheme, .dark)
    }

    private var handle: some View {
        Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStart ?? min(lift, Self.maxLift)
                        dragStart = start
                        lift = min(max(start - value.translation.height, 0), Self.maxLift).rounded()
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityElement()
            .accessibilityLabel(Text("Keyboard Height"))
            .accessibilityValue(Text("\(Int(lift)) points"))
            .accessibilityHint(Text("Drag up or down to move the keyboard."))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: lift = min(min(lift, Self.maxLift) + 24, Self.maxLift)
                case .decrement: lift = max(min(lift, Self.maxLift) - 24, 0)
                @unknown default: break
                }
            }
    }
}

// MARK: - Settings

private struct TouchpadSettings: View {
    @Binding var speed: Double
    @Binding var scrollSpeed: Double
    @Binding var keyboard: TerminalKeyboardChoice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Speed") {
                    LabeledContent("Pointer") { Slider(value: $speed, in: 0.6...4) }
                    LabeledContent("Scrolling") { Slider(value: $scrollSpeed, in: 0.3...3) }
                }
                Section {
                    Picker("Keyboard", selection: $keyboard) {
                        ForEach(TerminalKeyboardChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("ClaudeDeck's keyboard is the Mac's, as in Mac Screen, with ⌘ ⌥ ⌃. The system keyboard types any language and takes dictation.")
                }
                Section("Gestures") {
                    gesture("hand.point.up", "One finger: move the pointer")
                    gesture("hand.tap", "Tap: click · tap twice: double click")
                    gesture("hand.point.up.braille", "Two fingers: scroll · two-finger tap: right click")
                    gesture("hand.draw", "Touch and hold, then move: drag")
                    gesture("rectangle.3.group", "Three fingers up: Mission Control · sideways: spaces")
                }
            }
            .navigationTitle("Touchpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func gesture(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).font(.subheadline) } icon: { Image(systemName: symbol) }
    }
}
