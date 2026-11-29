import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct Datagram: Sendable {
    public var data: Data
    public var host: String
    public var port: UInt16
}

public enum SocketError: Error, CustomStringConvertible {
    case failed(String, Int32)
    case closed
    public var description: String {
        switch self {
        case .failed(let what, let e): return "\(what): \(String(cString: strerror(e))) (errno \(e))"
        case .closed: return "socket closed"
        }
    }
}

/// Minimal IPv4 UDP socket on POSIX calls (works the same on macOS and Linux, so the whole Govee stack can
/// be tested off-device). Receiving runs on a dedicated thread that also owns closing the fd.
public final class UDPSocket: @unchecked Sendable {
    private var fd: Int32
    private let lock = NSLock()
    private var stopRequested = false
    public private(set) var port: UInt16 = 0

    public init(bindPort: UInt16 = 0, reuse: Bool = true) throws {
        #if canImport(Glibc)
        let dgram = Int32(SOCK_DGRAM.rawValue)
        #else
        let dgram = SOCK_DGRAM
        #endif
        fd = socket(AF_INET, dgram, 0)
        guard fd >= 0 else { throw SocketError.failed("socket", errno) }
        var one: Int32 = 1
        if reuse {
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        var addr = UDPSocket.makeAddr(host: "0.0.0.0", port: bindPort)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { let e = errno; Darwin_close(fd); throw SocketError.failed("bind :\(bindPort)", e) }
        // learn the actual port when 0 was requested
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = UInt16(bigEndian: bound.sin_port)
    }

    deinit { stop(); lock.lock(); if fd >= 0 { Darwin_close(fd); fd = -1 }; lock.unlock() }

    static func makeAddr(host: String, port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        inet_pton(AF_INET, host, &a.sin_addr)
        return a
    }

    public func send(_ data: Data, to host: String, port: UInt16) throws {
        lock.lock(); let f = fd; lock.unlock()
        guard f >= 0 else { throw SocketError.closed }
        var addr = UDPSocket.makeAddr(host: host, port: port)
        let n = data.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(f, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if n < 0 { throw SocketError.failed("sendto \(host):\(port)", errno) }
    }

    /// Choose the outgoing interface for multicast sends (by that interface's IPv4 address).
    public func setMulticastInterface(_ address: String) {
        var a = in_addr()
        inet_pton(AF_INET, address, &a)
        lock.lock(); let f = fd; lock.unlock()
        guard f >= 0 else { return }
        setsockopt(f, Int32(IPPROTO_IP), IP_MULTICAST_IF, &a, socklen_t(MemoryLayout<in_addr>.size))
    }

    /// Start the receive thread. The stream ends (and the fd is closed) after `stop()`.
    public func datagrams() -> AsyncStream<Datagram> {
        AsyncStream { continuation in
            let thread = Thread { [self] in
                var buf = [UInt8](repeating: 0, count: 4096)
                while true {
                    lock.lock(); let f = fd; let stop = stopRequested; lock.unlock()
                    if stop || f < 0 { break }
                    var pfd = pollfd(fd: f, events: Int16(POLLIN), revents: 0)
                    let r = poll(&pfd, 1, 100)
                    if r <= 0 { continue }
                    var from = sockaddr_in()
                    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &from) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(f, &buf, buf.count, 0, $0, &len)
                        }
                    }
                    if n <= 0 { continue }
                    var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var sin = from.sin_addr
                    inet_ntop(AF_INET, &sin, &ip, socklen_t(INET_ADDRSTRLEN))
                    continuation.yield(Datagram(data: Data(buf[0..<n]), host: String(cString: ip),
                                                port: UInt16(bigEndian: from.sin_port)))
                }
                lock.lock(); if fd >= 0 { Darwin_close(fd); fd = -1 }; lock.unlock()
                continuation.finish()
            }
            thread.name = "lumen.udp.\(port)"
            thread.start()
            continuation.onTermination = { [weak self] _ in self?.stop() }
        }
    }

    public func stop() {
        lock.lock(); stopRequested = true; lock.unlock()
    }
}

/// `close` is shadowed by `UDPSocket.close`-style names in some contexts; call the libc one explicitly.
@inline(__always) private func Darwin_close(_ fd: Int32) {
    #if canImport(Darwin)
    Darwin.close(fd)
    #else
    Glibc.close(fd)
    #endif
}

// MARK: - Interfaces

public enum NetworkInterfaces {
    /// IPv4 addresses of interfaces that are up, not loopback and multicast-capable (VPNs/NICs included).
    public static func multicastCapableIPv4() -> [String] {
        var out: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return out }
        defer { freeifaddrs(head) }
        #if canImport(Darwin)
        let IFF_MCAST: UInt32 = 0x8000
        #else
        let IFF_MCAST: UInt32 = 0x1000
        #endif
        let IFF_UP_: UInt32 = 0x1, IFF_LOOP: UInt32 = 0x8
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            let flags = UInt32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP_ != 0, flags & IFF_LOOP == 0, flags & IFF_MCAST != 0,
                  let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &sin, &buf, socklen_t(INET_ADDRSTRLEN))
            out.append(String(cString: buf))
        }
        return out
    }
}
