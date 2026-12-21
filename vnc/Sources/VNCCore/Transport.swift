// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

/// Where the client's bytes go. The phone's is a `URLSessionWebSocketTask` (one binary frame per
/// send); a test's is a recorded stream. RFB is a byte stream, so nothing above this cares how it
/// is framed.
public protocol Transport: AnyObject, Sendable {
    /// One chunk out. RFB messages may be split across chunks or packed into one; the client only
    /// ever relies on the order.
    func send(_ bytes: Data) throws
    /// One chunk in, or nil at the peer's end. Blocks (suspends) until there is one.
    func receive() async throws -> Data?
    /// The viewer is done, however it ended.
    func close()
}

/// A transport over an in-memory queue of chunks: the tests' replay stream. `sent` is every byte
/// the core wrote, in order, so a test can assert the client's replies byte for byte.
public final class ReplayTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [Data]
    private var outbound: [Data] = []
    private var closed = false
    /// When true, `send` throws (a socket that went away mid-handshake).
    public var failsSends = false

    public init(_ chunks: [Data] = []) {
        inbound = chunks
    }

    public convenience init(_ chunk: Data) {
        self.init([chunk])
    }

    /// Feed the script another chunk (the "server" answering).
    public func push(_ chunk: Data) {
        lock.withLock { inbound.append(chunk) }
    }

    public var sent: Data {
        lock.withLock { outbound.reduce(into: Data()) { $0.append($1) } }
    }

    public var sentChunks: [Data] {
        lock.withLock { outbound }
    }

    public var isClosed: Bool { lock.withLock { closed } }

    public func send(_ bytes: Data) throws {
        if failsSends { throw RFBError.closed }
        lock.withLock { outbound.append(bytes) }
    }

    public func receive() async throws -> Data? {
        while true {
            let next = lock.withLock { inbound.isEmpty ? nil : inbound.removeFirst() }
            if let next { return next }
            if lock.withLock({ closed }) { return nil }
            try await Task.sleep(nanoseconds: 200_000)
        }
    }

    public func close() {
        lock.withLock { closed = true }
    }
}
