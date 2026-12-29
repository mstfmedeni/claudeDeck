import Darwin
import Foundation
import Testing
@testable import ClaudeDeckCore

/// The loopback forwarder screen sharing reaches the in-app Tailscale node through, against a
/// local echo server and a dialer that uses plain sockets.
@Suite(.serialized) struct LoopbackForwarderTests {
    @Test func carriesBytesBothWays() throws {
        let echo = try #require(EchoServer())
        let forwarder = try #require(LoopbackForwarder(host: "127.0.0.1", port: echo.port, dialer: SocketDialer()))
        defer { forwarder.stop(); echo.stop() }
        let client = try #require(Self.connect(forwarder.localPort))
        defer { close(client) }
        let message = Array("hello through the relay".utf8)
        #expect(Self.send(client, message))
        #expect(Self.receive(client, count: message.count) == message)
    }

    @Test func carriesSeveralConnectionsAtOnce() throws {
        let echo = try #require(EchoServer())
        let forwarder = try #require(LoopbackForwarder(host: "127.0.0.1", port: echo.port, dialer: SocketDialer()))
        defer { forwarder.stop(); echo.stop() }
        let clients = (0..<4).compactMap { _ in Self.connect(forwarder.localPort) }
        defer { clients.forEach { close($0) } }
        #expect(clients.count == 4)
        for (index, client) in clients.enumerated() {
            let message = Array("connection \(index)".utf8)
            #expect(Self.send(client, message))
            #expect(Self.receive(client, count: message.count) == message)
        }
    }

    @Test func halfCloseReachesTheOtherSide() throws {
        let echo = try #require(EchoServer())
        let forwarder = try #require(LoopbackForwarder(host: "127.0.0.1", port: echo.port, dialer: SocketDialer()))
        defer { forwarder.stop(); echo.stop() }
        let client = try #require(Self.connect(forwarder.localPort))
        defer { close(client) }
        let message = Array("last words".utf8)
        #expect(Self.send(client, message))
        shutdown(client, SHUT_WR)
        // The echo server answers, then closes once it reads EOF: the client gets both.
        #expect(Self.receive(client, count: message.count) == message)
        #expect(Self.receive(client, count: 1) == [])
    }

    @Test func failedDialResetsTheConnection() throws {
        let forwarder = try #require(LoopbackForwarder(host: "127.0.0.1", port: 9, dialer: FailingDialer()))
        defer { forwarder.stop() }
        let client = try #require(Self.connect(forwarder.localPort))
        defer { close(client) }
        Self.setTimeout(client, seconds: 3)
        var byte: UInt8 = 0
        let count = read(client, &byte, 1)
        #expect(count <= 0)
    }

    @Test func stoppedForwarderNoLongerListens() throws {
        let forwarder = try #require(LoopbackForwarder(host: "127.0.0.1", port: 9, dialer: FailingDialer()))
        #expect(forwarder.isListening)
        forwarder.stop()
        #expect(!forwarder.isListening)
        Thread.sleep(forTimeInterval: 0.1)
        #expect(Self.connect(forwarder.localPort) == nil)
    }

    // MARK: Helpers

    static func connect(_ port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in.loopback(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        setTimeout(fd, seconds: 5)
        return fd
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func send(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    /// Up to `count` bytes (fewer when the connection ends first).
    static func receive(_ fd: Int32, count: Int) -> [UInt8] {
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: max(count, 1))
        while result.count < count {
            let got = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, count - result.count) }
            guard got > 0 else { break }
            result += buffer[0..<got]
        }
        return result
    }
}

private extension sockaddr_in {
    static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        address.sin_port = port.bigEndian
        return address
    }
}

/// Dials with plain sockets (the in-app node's stand-in).
private final class SocketDialer: RemoteDialer {
    func dial(host: String, port: UInt16, completion: @escaping @Sendable (Result<Int32, Error>) -> Void) {
        DispatchQueue.global().async {
            if let fd = LoopbackForwarderTests.connect(port) {
                var none = timeval(tv_sec: 0, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
                completion(.success(fd))
            } else {
                completion(.failure(POSIXError(.ECONNREFUSED)))
            }
        }
    }
}

private final class FailingDialer: RemoteDialer {
    func dial(host: String, port: UInt16, completion: @escaping @Sendable (Result<Int32, Error>) -> Void) {
        DispatchQueue.global().async { completion(.failure(POSIXError(.EHOSTUNREACH))) }
    }
}

/// Echoes every connection's bytes back and closes once the client half-closes.
private final class EchoServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32

    init?() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in.loopback(0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard bound == 0, listen(fd, 8) == 0,
            withUnsafeMutablePointer(to: &address, {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }) == 0
        else {
            close(fd)
            return nil
        }
        self.fd = fd
        port = UInt16(bigEndian: address.sin_port)
        let listener = fd
        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread {
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let got = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress, $0.count) }
                        guard got > 0 else { break }
                        _ = buffer.withUnsafeBytes { write(client, $0.baseAddress, got) }
                    }
                    close(client)
                }
            }
        }
    }

    func stop() {
        shutdown(fd, SHUT_RDWR)
        close(fd)
    }
}
