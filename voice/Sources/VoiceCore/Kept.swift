import CryptoKit
import Darwin
import Foundation

/// Where the saved steps' signing key comes from. The app uses the login keychain; tests use a fake in memory.
public protocol KeptKey: Sendable {
    /// The 32-byte key. Nil when there is none, or when reading it would need a prompt. `create` makes one if missing.
    func key(create: Bool) throws -> Data?
}

public struct KeptError: LocalizedError, Equatable, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }

    public static let changed = KeptError("The saved steps cannot be trusted, so they are not used: the keychain is locked, or something else changed them.")
    public static let tooMany = KeptError("Only 100 saved things can be kept. Forget one first.")
    public static let moveFailed = KeptError("The saved steps could not be moved aside.")
}

/// Everything the app keeps: named routines, and the user's names for buttons on one site.
public struct Kept: Codable, Equatable, Sendable {
    public var routines: [ReplayRoutine]
    public var buttons: [ButtonName]

    public init(routines: [ReplayRoutine] = [], buttons: [ButtonName] = []) {
        self.routines = routines
        self.buttons = buttons
    }

    public var count: Int { routines.count + buttons.count }

    public func routine(named name: String) -> ReplayRoutine? {
        let wanted = Replay.sentenceKey(name)
        guard !wanted.isEmpty else { return nil }
        return routines.first { Replay.sentenceKey($0.name) == wanted }
    }

    public mutating func put(_ routine: ReplayRoutine) throws {
        let wanted = Replay.sentenceKey(routine.name)
        if let index = routines.firstIndex(where: { Replay.sentenceKey($0.name) == wanted }) {
            routines[index] = routine
        } else {
            guard count < 100 else { throw KeptError.tooMany }
            routines.append(routine)
        }
    }

    public mutating func put(_ button: ButtonName) throws {
        if let index = buttons.firstIndex(where: { Replay.sameButton($0, button) }) {
            buttons[index] = button
        } else {
            guard count < 100 else { throw KeptError.tooMany }
            buttons.append(button)
        }
    }

    @discardableResult
    public mutating func removeRoutine(named name: String) -> Bool {
        let wanted = Replay.sentenceKey(name)
        guard let index = routines.firstIndex(where: { Replay.sentenceKey($0.name) == wanted }) else { return false }
        routines.remove(at: index)
        return true
    }

    public func buttons(named name: String) -> [ButtonName] {
        let wanted = Replay.nameKey(name)
        guard !wanted.isEmpty else { return [] }
        return buttons.filter { Replay.targetKey($0.words) == wanted }
    }

    @discardableResult
    public mutating func removeButtons(named name: String) -> [ButtonName] {
        let wanted = Replay.nameKey(name)
        guard !wanted.isEmpty else { return [] }
        let removed = buttons.filter { Replay.targetKey($0.words) == wanted }
        buttons.removeAll { Replay.targetKey($0.words) == wanted }
        return removed
    }
}

/// `~/.wrangle/voice-kept.json`: a header, an HMAC-SHA256 over the exact payload bytes, then the payload.
/// Written whole to a 0600 file and renamed into place. A file that does not match is never overwritten.
public struct KeptStore: Sendable {
    public static let header = "wrangle-kept-v1"
    public static let maximumBytes = 1_000_000
    public static let forgetQuestion = "Forget everything saved?"

    public let file: URL
    public let key: KeptKey

    public init(file: URL, key: KeptKey) {
        self.file = file
        self.key = key
    }

    public static func defaultFile(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL {
        home.appendingPathComponent(".wrangle", isDirectory: true).appendingPathComponent("voice-kept.json")
    }

    public func load() throws -> Kept {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if errno == ENOENT { return Kept() }
            throw KeptError.changed
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
              UInt64(info.st_size) <= UInt64(Self.maximumBytes),
              let data = try? Data(contentsOf: file), data.count <= Self.maximumBytes else {
            throw KeptError.changed
        }
        return try Self.open(data, key: key)
    }

    /// Moves the file aside only after a yes, and works even when the file is refused.
    public func forgetEverything(confirmed: Bool) throws -> Bool {
        guard confirmed else { return false }
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        let old = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".old")
        guard rename(file.path, old.path) == 0 else { throw KeptError.moveFailed }
        return true
    }

    public func save(_ kept: Kept) throws {
        guard kept.count <= 100 else { throw KeptError.tooMany }
        // Never write over a file that does not match, or whose key cannot be read.
        if FileManager.default.fileExists(atPath: file.path) { _ = try load() }
        let read: Data?
        do { read = try key.key(create: true) } catch { throw KeptError.changed }
        guard let keyData = read, keyData.count == 32 else { throw KeptError.changed }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(kept)
        let mac = Self.hex(HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: keyData)))
        var data = Data("\(Self.header)\n\(mac)\n".utf8)
        data.append(payload)
        try Self.write(data, to: file)
    }

    static func open(_ data: Data, key: KeptKey) throws -> Kept {
        guard let first = data.firstIndex(of: 0x0A),
              let second = data[data.index(after: first)...].firstIndex(of: 0x0A) else { throw KeptError.changed }
        let header = data[..<first]
        let macData = data[data.index(after: first)..<second]
        let payload = Data(data[data.index(after: second)...])
        guard String(decoding: header, as: UTF8.self) == Self.header, macData.count == 64,
              let mac = String(data: macData, encoding: .utf8),
              mac.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw KeptError.changed }

        let read: Data?
        do { read = try key.key(create: false) } catch { throw KeptError.changed }
        guard let keyData = read, keyData.count == 32 else { throw KeptError.changed }
        let expected = Self.hex(HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: keyData)))
        guard Self.constantTimeEqual(Array(mac.utf8), Array(expected.utf8)) else { throw KeptError.changed }
        guard let kept = try? JSONDecoder().decode(Kept.self, from: payload), kept.count <= 100 else {
            throw KeptError.changed
        }
        return kept
    }

    private static func write(_ data: Data, to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".voice-kept-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: temporary.path) else { throw KeptError.changed }
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(atPath: temporary.path)
            throw error
        }
        if rename(temporary.path, file.path) != 0 {
            try? FileManager.default.removeItem(atPath: temporary.path)
            throw KeptError.changed
        }
    }

    private static func hex(_ code: HMAC<SHA256>.MAC) -> String {
        code.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ one: [UInt8], _ other: [UInt8]) -> Bool {
        guard one.count == other.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(one, other) { difference |= a ^ b }
        return difference == 0
    }
}
