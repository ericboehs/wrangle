import CryptoKit
import Foundation
import Security
import Synchronization

/// Shown to the user: why the app does not start, or does not run something.
public struct Refusal: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// What the app may run, fixed when `wrangle voice` built it (voice_sealing.rb) and signed with it. Whatever the app
/// starts has its permissions, and any program can start the app, so nothing it is told at launch, and no file that has
/// changed since, decides what that is.
public struct Seal: Codable, Equatable, Sendable {
    public static let key = "WrangleSeal"
    public static let changed = "Wrangle has changed since Wrangle Voice was built. Quit it and run `wrangle voice` again."
    static let deepest = 40

    public let ruby, wrangle, home, pi, relay, path: String
    /// The Mac tools by name, each of them in `files` too.
    public let tools: [String: String]
    public var destinations: EarlyDestinations? = nil
    /// SHA-256 by path, of files and of whole folders.
    public let files: [String: String]

    /// The seal of the running app. Its signature must be whole, and be the one the kernel started this process with.
    public static func own() throws -> Seal {
        var hash = [UInt8](repeating: 0, count: 20)
        guard csops(getpid(), 5 /* CS_OPS_CDHASH */, &hash, hash.count) == 0 else { throw Refusal(changed) }
        return try read(Bundle.main.bundleURL, running: Data(hash))
    }

    /// Info.plist as the signature covers it: Security checks the very bytes it hands over here.
    static func read(_ app: URL, running: Data?) throws -> Seal {
        var code: SecStaticCode?
        var info: CFDictionary?
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess, let info = info as? [CFString: Any],
              let hash = info[kSecCodeInfoUnique] as? Data, running == nil || running == hash,
              let plist = info[kSecCodeInfoPList] as? [String: Any], let text = plist[key] as? String,
              let seal = try? JSONDecoder().decode(Seal.self, from: Data(text.utf8)) else { throw Refusal(changed) }
        return seal
    }

    /// As sealed.rb computes it. A folder's is that of its names and their digests, without those that start with a dot.
    static func digest(_ path: String) -> String { read(path).digest }

    /// The digest, and the stamps of the very files it was made from: with a folder swapped in between and back, the
    /// stamps of the one could otherwise be kept for the contents of the other.
    static func read(_ path: String, depth: Int = 0) -> (digest: String, stamps: [String]) {
        var info = stat()
        guard stat(path, &info) == 0 else { return ("absent", [path]) }
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            return (try? contents(path)) ?? ("unreadable", [path])
        case S_IFDIR where depth < deepest:
            var lines = "", stamps = [stamp(path, info)]
            for name in names(path) {
                let inside = read(path + "/" + name, depth: depth + 1)
                lines += "\(name)\0\(inside.digest)\n"
                stamps += inside.stamps
            }
            return (hex(SHA256.hash(data: Data(lines.utf8))), stamps)
        default: return ("other", [stamp(path, info)])
        }
    }

    /// Cheap to compare. A file's change time cannot be set back, so any write shows.
    static func stamps(_ path: String, depth: Int = 0) -> [String] {
        var info = stat()
        guard stat(path, &info) == 0 else { return [path] }
        let own = stamp(path, info)
        guard info.st_mode & S_IFMT == S_IFDIR, depth < deepest else { return [own] }
        return names(path).reduce(into: [own]) { $0 += stamps(path + "/" + $1, depth: depth + 1) }
    }

    private static func stamp(_ path: String, _ info: stat) -> String {
        let changed = info.st_ctimespec
        return "\(path) \(info.st_dev) \(info.st_ino) \(info.st_size) \(changed.tv_sec).\(changed.tv_nsec)"
    }

    /// In pieces: the speech model's largest file is 600 MB.
    private static func contents(_ path: String) throws -> (digest: String, stamps: [String]) {
        // Never waits, should it be a pipe by now.
        let opened = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard opened >= 0 else { throw Refusal(changed) }
        let file = FileHandle(fileDescriptor: opened, closeOnDealloc: false)
        defer { try? file.close() }
        // Before the contents, so that a write during them shows next time.
        var info = stat()
        guard fstat(opened, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Refusal(changed) }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let piece = try file.read(upToCount: 1 << 20), !piece.isEmpty else { return false }
            hash.update(data: piece)
            return true
        }) {}
        return (hex(hash.finalize()), [stamp(path, info)])
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private static func names(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }
}

@_silgen_name("csops")
private func csops(_ pid: pid_t, _ operation: UInt32, _ into: UnsafeMutableRawPointer, _ size: Int) -> Int32

/// Starts Wrangle's own commands, and nothing else, once every file they are made of has been found as it was sealed.
public final class Runner: Sendable {
    public let seal: Seal
    /// By path, as they were when the digests last matched.
    private let stamps: Mutex<[String: [String]]>

    /// Reads everything once. Whatever changes from here on shows in the stamps.
    public init(_ seal: Seal) throws {
        self.seal = seal
        let paths = seal.files.keys.sorted()
        let read = seal.files.reduce(into: [:]) { $0[$1.key] = Seal.read($1.key) }
        stamps = Mutex(read.mapValues(\.stamps))
        let fixed = [seal.ruby, seal.wrangle] + seal.tools.values
        guard fixed.allSatisfy({ file in paths.contains { file == $0 || file.hasPrefix($0 + "/") } }),
              paths.allSatisfy({ read[$0]?.digest == seal.files[$0] }) else { throw Refusal(Seal.changed) }
    }

    /// Throws once a file is not as it was sealed. A stamp also changes for a hidden file beside it, or an edit taken
    /// back: then the contents decide, and the new stamp is kept if they are the same.
    func check() throws {
        for (path, digest) in seal.files {
            let now = Seal.stamps(path)
            guard stamps.withLock({ $0[path] }) != now else { continue }
            let read = Seal.read(path)
            guard read.digest == digest else { throw Refusal(Seal.changed) }
            stamps.withLock { $0[path] = read.stamps }
        }
    }

    /// `command`, with the files looked at away from the main thread.
    @MainActor public func ready(_ args: [String], _ extra: [String: String] = [:]) async throws -> Process {
        try await Task.detached { try self.check() }.value
        try Task.checkCancellation()
        return try unchecked(args, extra)
    }

    /// `wrangle ARGS`, not started yet, with none of the environment the app was given but what is listed here.
    public func command(_ args: [String], _ extra: [String: String] = [:]) throws -> Process {
        try check()
        return try unchecked(args, extra)
    }

    private func unchecked(_ args: [String], _ extra: [String: String]) throws -> Process {
        let child = Process()
        child.executableURL = URL(filePath: seal.ruby)
        child.arguments = [seal.wrangle] + args
        child.environment = try environment(ProcessInfo.processInfo.environment).merging(extra) { $1 }
        child.currentDirectoryURL = URL(filePath: "/")
        return child
    }

    /// Language, how the pointer is shown, and that clicks go by the mouse alone: the user's, and harmless whoever set them.
    static let kept: Set = ["LANG", "LC_ALL", "LC_CTYPE", "WRANGLE_SHOW_POINTER", "WRANGLE_POINTER_MS", "WRANGLE_POINTER_WARP",
                            "WRANGLE_DIRECT_PRESS",
                            "WRANGLE_OVERLAY_AUTOSTART", "WRANGLE_OVERLAY_CURSOR", "WRANGLE_OVERLAY_IDLE"]
    /// Not even for pi and the relay, which run without the permissions: these load code or choose programs.
    static let dropped = ["DYLD_", "LD_", "NODE_", "BUN_", "RUBY", "GEM_", "BUNDLE", "WRANGLE_"]
    /// But this one: certificates, needed behind some company proxies.
    static let certificates = "NODE_EXTRA_CA_CERTS"

    func environment(_ given: [String: String]) throws -> [String: String] {
        var env = given.filter { Self.kept.contains($0.key) }
        env.merge(account) { $1 }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["RUBYOPT"] = "--disable-gems"
        env["OPENSSL_CONF"] = "/dev/null"
        env["WRANGLE_HOME"] = seal.home
        var outside = given.filter { name, _ in
            name == Self.certificates || !Self.dropped.contains { name.hasPrefix($0) }
        }
        outside.merge(account) { $1 }
        outside["PATH"] = seal.path
        struct Told: Encodable { let tools, files: [String: String] }
        env["WRANGLE_SEAL"] = String(decoding: try JSONEncoder().encode(Told(tools: seal.tools, files: seal.files)), as: UTF8.self)
        env["WRANGLE_OUTSIDE"] = String(decoding: try JSONEncoder().encode(outside), as: UTF8.self)
        return env
    }

    /// Who the user is and where their files are, from the system and not from the environment.
    private var account: [String: String] {
        guard let user = getpwuid(getuid()) else { return [:] }
        let name = String(cString: user.pointee.pw_name)
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        let known = confstr(_CS_DARWIN_USER_TEMP_DIR, &folder, folder.count) > 0
        return ["HOME": String(cString: user.pointee.pw_dir), "USER": name, "LOGNAME": name,
                "TMPDIR": known ? folder.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : "/tmp"]
    }
}
