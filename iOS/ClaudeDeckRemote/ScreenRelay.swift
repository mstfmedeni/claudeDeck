import Foundation
import ScreenSharingKit

/// Mac Screen through the in-app Tailscale node: libsharing dials OS sockets, which can't reach
/// a 100.x address without the Tailscale app's VPN. While in-app Tailscale is on and that VPN
/// isn't up, a tailnet address is handed to screen sharing as a 127.0.0.1 forwarder
/// (`LoopbackForwarder`) whose connections the node carries. Plain VNC only: High Performance
/// media is UDP (see `ConnectionRelay`).
final class ScreenRelay: ConnectionRelay, @unchecked Sendable {
    private let dialer: RemoteDialer
    private let lock = NSLock()
    private var forwarders: [String: LoopbackForwarder] = [:]

    init(dialer: RemoteDialer) {
        self.dialer = dialer
    }

    /// Installs the relay for the app's screen sharing.
    @MainActor static func install(_ tailnet: InAppTailnet) {
        ScreenSharingRelay.current = ScreenRelay(dialer: tailnet.dialer)
    }

    /// Whether `host` goes through the node now: in-app Tailscale on (read from defaults: this
    /// runs off the main actor), a tailnet address, and no Tailscale VPN to reach it directly.
    static func relays(_ host: String) -> Bool {
        UserDefaults.standard.bool(forKey: InAppTailnet.enabledKey)
            && InAppTailscale.isTailnetAddress(host)
            && !RemoteRoutePlan.hasTailscaleVPN(NetworkInterface.current())
    }

    func relayedAddress(host: String, port: Int) -> (host: String, port: Int)? {
        guard Self.relays(host), let target = UInt16(exactly: port) else { return nil }
        let key = "\(host)|\(port)"
        return lock.withLock {
            if let forwarder = forwarders[key], forwarder.isListening {
                return ("127.0.0.1", Int(forwarder.localPort))
            }
            forwarders[key]?.stop()
            guard let forwarder = LoopbackForwarder(host: host, port: target, dialer: dialer) else {
                forwarders[key] = nil
                return nil
            }
            forwarders[key] = forwarder
            return ("127.0.0.1", Int(forwarder.localPort))
        }
    }

    func answers(host: String, port: Int, timeout: TimeInterval) async -> Bool? {
        guard Self.relays(host), let target = UInt16(exactly: port) else { return nil }
        // A real dial through the node (a loopback listener always accepts), closed right away.
        return await withCheckedContinuation { continuation in
            let once = OnceFlag()
            dialer.dial(host: host, port: target) { result in
                let answered: Bool
                switch result {
                case .success(let fd):
                    close(fd)
                    answered = true
                case .failure:
                    answered = false
                }
                if once.claim() { continuation.resume(returning: answered) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: false) }
            }
        }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            guard !done else { return false }
            done = true
            return true
        }
    }
}
