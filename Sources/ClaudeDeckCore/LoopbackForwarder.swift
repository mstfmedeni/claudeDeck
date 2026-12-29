import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A 127.0.0.1 listener whose connections are carried to `host`:`port` through a `RemoteDialer`
/// (the in-app Tailscale node): code that only dials OS sockets (screen sharing's libsharing)
/// reaches an address only the dialer can.
///
/// Each accepted connection gets its own dial; bytes are copied both ways on threads of their
/// own until either side closes. A failed dial resets the accepted connection, so the client sees
/// the failure at once. The listener can die while the app is suspended: `isListening` turns
/// false and the owner makes a new one.
public final class LoopbackForwarder: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    /// The loopback port connections are taken on.
    public let localPort: UInt16

    private let dialer: RemoteDialer
    private let listener: Int32
    private let lock = NSLock()
    private var closed = false
    private var connections: Set<Int32> = []

    /// Starts listening (on an ephemeral port); nil if the socket can't be set up.
    public init?(host: String, port: UInt16, dialer: RemoteDialer) {
        self.host = host
        self.port = port
        self.dialer = dialer
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        Self.noSigPipe(fd)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            return nil
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listener = fd
        localPort = UInt16(bigEndian: address.sin_port)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
    }

    deinit { stop() }

    private static let acceptQueue = DispatchQueue(label: "ClaudeDeck.loopback-forwarder", qos: .userInitiated)
    private var acceptSource: DispatchSourceRead?

    /// Whether connections are still taken: not stopped, and the socket wasn't reclaimed (iOS
    /// marks a suspended app's sockets defunct; they report an error or hang-up).
    public var isListening: Bool {
        // Under the lock: the listener is only closed after `closed` is set.
        let healthy: Bool? = lock.withLock {
            guard !closed else { return nil }
            var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, 0)
            let broken = ready < 0 || poller.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            return !broken && getsockopt(listener, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0
        }
        guard let healthy else { return false }
        if !healthy { stop() }
        return healthy
    }

    /// Stops listening and ends every connection carried (their threads close them).
    public func stop() {
        let stopping: Bool = lock.withLock {
            guard !closed else { return false }
            closed = true
            // Under the lock, so none of these fds is closed (and its number reused) meanwhile.
            for fd in connections { shutdown(fd, SHUT_RDWR) }
            return true
        }
        // The source's cancel handler closes the listener.
        if stopping { acceptSource?.cancel() }
    }

    private func acceptPending() {
        var aborted = 0
        while lock.withLock({ !closed }) {
            let client = accept(listener, nil, nil)
            if client < 0 {
                switch errno {
                case EINTR: continue
                case EAGAIN: return
                // A connection reset before it was taken; many in a row: the listener is gone.
                case ECONNABORTED where aborted < 8:
                    aborted += 1
                    continue
                // The socket was reclaimed while the app was suspended (or ran out of fds).
                default:
                    stop()
                    return
                }
            }
            aborted = 0
            // Accepted sockets inherit O_NONBLOCK; the copying threads block.
            Self.blocking(client)
            Self.noSigPipe(client)
            Self.noDelay(client)
            guard track(client) else {
                close(client)
                return
            }
            dialer.dial(host: host, port: port) { [weak self] result in
                guard let self else {
                    Self.reset(client)
                    if case .success(let remote) = result { close(remote) }
                    return
                }
                switch result {
                case .success(let remote):
                    Self.blocking(remote)
                    Self.noSigPipe(remote)
                    guard self.track(remote) else {
                        close(remote)
                        self.release(client, reset: true)
                        return
                    }
                    self.splice(client, remote)
                case .failure:
                    self.release(client, reset: true)
                }
            }
        }
    }

    /// Copies both ways; the fds are closed once both directions are done.
    private func splice(_ a: Int32, _ b: Int32) {
        let group = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            group.enter()
            let thread = Thread {
                Self.copy(from: from, to: to)
                group.leave()
            }
            thread.name = "ClaudeDeck.loopback-copy"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.notify(queue: .global(qos: .utility)) {
            self.release(a, reset: false)
            self.release(b, reset: false)
        }
    }

    /// Reads `from` until it ends, writing everything to `to`, then half-closes `to` (or, on an
    /// error, shuts both down so the other direction ends too).
    private static func copy(from: Int32, to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(from, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count == 0 {
                shutdown(to, SHUT_WR)
                return
            }
            guard count > 0, writeAll(to, buffer, count) else {
                shutdown(from, SHUT_RDWR)
                shutdown(to, SHUT_RDWR)
                return
            }
        }
    }

    private static func writeAll(_ fd: Int32, _ buffer: [UInt8], _ count: Int) -> Bool {
        var sent = 0
        while sent < count {
            let written = buffer.withUnsafeBytes { write(fd, $0.baseAddress! + sent, count - sent) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { return false }
            sent += written
        }
        return true
    }

    private func track(_ fd: Int32) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            connections.insert(fd)
            return true
        }
    }

    /// Closes a carried fd (once; under the lock, see `stop`).
    private func release(_ fd: Int32, reset: Bool) {
        lock.withLock {
            guard connections.remove(fd) != nil else { return }
            if reset { Self.reset(fd) } else { close(fd) }
        }
    }

    private static func blocking(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
    }

    private static func noSigPipe(_ fd: Int32) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func noDelay(_ fd: Int32) {
        var yes: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Closes with a reset (SO_LINGER 0): the client's connection fails instead of reading EOF.
    private static func reset(_ fd: Int32) {
        var linger = Darwin.linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
        close(fd)
    }
}
