import Darwin
import Foundation

/// Persistent VNC session pieces: the socket path/id, the one-line JSON protocol, the idle timer
/// and the live/stale socket check. Pure so they can be unit-tested without a daemon.
public struct VNCSessionRequest: Codable, Equatable, Sendable {
    public var args: [String]
    public var cwd: String
    public var env: [String: String]

    public init(args: [String], cwd: String, env: [String: String]) {
        self.args = args
        self.cwd = cwd
        self.env = env
    }
}

public struct VNCSessionResponse: Codable, Equatable, Sendable {
    public var stdout: String
    public var stderr: String
    public var exit: Int

    public init(stdout: String, stderr: String, exit: Int) {
        self.stdout = stdout
        self.stderr = stderr
        self.exit = exit
    }
}

public enum VNCSessionProtocol {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public static func encodeRequest(_ request: VNCSessionRequest) -> Data {
        var data = (try? encoder.encode(request)) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func encodeResponse(_ response: VNCSessionResponse) -> Data {
        var data = (try? encoder.encode(response)) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func decodeRequest(_ data: Data) -> VNCSessionRequest? {
        try? JSONDecoder().decode(VNCSessionRequest.self, from: data)
    }

    public static func decodeResponse(_ data: Data) -> VNCSessionResponse? {
        try? JSONDecoder().decode(VNCSessionResponse.self, from: data)
    }

    /// Only `WRANGLE_VNC_*` variables, never the password file or any password-bearing key.
    public static func filterEnvironment(_ env: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in env where key.hasPrefix("WRANGLE_VNC_") {
            if key.uppercased().contains("PASSWORD") { continue }
            out[key] = value
        }
        return out
    }
}

public enum VNCSession {
    /// A short stable hash of endpoint + username, used for the socket and log names.
    public static func id(endpoint: String, username: String? = nil) -> String {
        let input = endpoint + "\0" + (username ?? "")
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(format: "%08x", UInt32(truncatingIfNeeded: hash >> 32))
    }

    public static func directory(home: String) -> URL {
        URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("vnc", isDirectory: true)
    }

    public static func socketPath(home: String, endpoint: String, username: String? = nil) -> String {
        directory(home: home).appendingPathComponent("session-\(id(endpoint: endpoint, username: username)).sock").path
    }

    public static func logPath(home: String, endpoint: String, username: String? = nil) -> String {
        directory(home: home).appendingPathComponent("session-\(id(endpoint: endpoint, username: username)).log").path
    }

    /// Whether a Unix socket at `path` accepts a connection (false for a missing path or a stale
    /// socket file left behind by a dead daemon).
    public static func socketIsLive(path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return false }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() {
                    destination[index] = CChar(bitPattern: byte)
                }
                destination[bytes.count] = 0
            }
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                connect(fd, socketPointer, length)
            }
        }
        return result == 0
    }
}

public enum SessionIdle {
    public static let defaultSeconds: TimeInterval = 600

    /// `WRANGLE_VNC_SESSION_IDLE` in seconds (default 600); invalid values fall back to the default.
    public static func configuredSeconds(environment: [String: String]) -> TimeInterval {
        guard let raw = environment["WRANGLE_VNC_SESSION_IDLE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty, let value = Double(raw), value.isFinite
        else { return defaultSeconds }
        return max(0, value)
    }

    public static func remaining(lastActivity: Date, now: Date, idle: TimeInterval) -> TimeInterval {
        max(0, idle - now.timeIntervalSince(lastActivity))
    }

    public static func shouldExit(lastActivity: Date, now: Date, idle: TimeInterval) -> Bool {
        now.timeIntervalSince(lastActivity) >= idle
    }
}
