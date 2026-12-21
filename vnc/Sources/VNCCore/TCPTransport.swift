import Darwin
import Foundation

/// A connection or socket failure: the CLI prints this as one line and exits 5.
public struct VNCTransportError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// A plain TCP `Transport` for a local tunnel or a LAN VNC server. Connects with a 5-second
/// timeout and reads until EOF (which `receive` reports as nil).
public final class TCPTransport: Transport, @unchecked Sendable {
    public let host: String
    public let port: UInt16
    private let lock = NSLock()
    private var fd: Int32

    public init(host: String, port: UInt16, connectTimeout: TimeInterval = 5) throws {
        self.host = host
        self.port = port
        fd = -1
        let descriptor = try Self.connect(host: host, port: port, timeout: connectTimeout)
        var one: Int32 = 1
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        fd = descriptor
    }

    deinit { close() }

    private static func connect(host: String, port: UInt16, timeout: TimeInterval) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw VNCTransportError("cannot resolve \(host): \(String(cString: gai_strerror(status)))")
        }
        defer { freeaddrinfo(result) }

        let deadline = Date().addingTimeInterval(timeout)
        var lastError: Int32 = ECONNREFUSED
        var candidate: UnsafeMutablePointer<addrinfo>? = first
        while let info = candidate {
            defer { candidate = info.pointee.ai_next }
            let descriptor = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard descriptor >= 0 else {
                lastError = errno
                continue
            }
            let flags = fcntl(descriptor, F_GETFL, 0)
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
            let rc = Darwin.connect(descriptor, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if rc == 0 {
                _ = fcntl(descriptor, F_SETFL, flags)
                return descriptor
            }
            guard errno == EINPROGRESS else {
                lastError = errno
                Darwin.close(descriptor)
                continue
            }
            let remaining = max(0, deadline.timeIntervalSinceNow)
            var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&poller, 1, Int32(remaining * 1000))
            if ready <= 0 {
                lastError = ready == 0 ? ETIMEDOUT : errno
                Darwin.close(descriptor)
                continue
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length)
            guard socketError == 0 else {
                lastError = socketError
                Darwin.close(descriptor)
                continue
            }
            _ = fcntl(descriptor, F_SETFL, flags)
            return descriptor
        }
        throw VNCTransportError("cannot connect to \(host):\(port): \(String(cString: strerror(lastError)))")
    }

    public func send(_ bytes: Data) throws {
        let descriptor = lock.withLock { fd }
        guard descriptor >= 0 else { throw RFBError.closed }
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let wrote = Darwin.send(descriptor, base + sent, raw.count - sent, 0)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    throw VNCTransportError("send failed: \(String(cString: strerror(errno)))")
                }
                sent += wrote
            }
        }
    }

    public func receive() async throws -> Data? {
        let descriptor = lock.withLock { fd }
        guard descriptor >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            // wrangle: poll in short slices so cancelling a reader task unblocks it, and a session
            // daemon can stop its update reader without leaving it competing for the socket.
            if Task.isCancelled { throw CancellationError() }
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                throw VNCTransportError("receive failed: \(String(cString: strerror(errno)))")
            }
            if ready == 0 { continue }
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.recv(descriptor, raw.baseAddress, raw.count, 0)
            }
            if count > 0 { return Data(buffer.prefix(count)) }
            if count == 0 { return nil }
            if errno == EINTR { continue }
            if errno == ECONNRESET { return nil }
            throw VNCTransportError("receive failed: \(String(cString: strerror(errno)))")
        }
    }

    public func close() {
        let descriptor = lock.withLock { () -> Int32 in
            let current = fd
            fd = -1
            return current
        }
        guard descriptor >= 0 else { return }
        shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
    }
}
