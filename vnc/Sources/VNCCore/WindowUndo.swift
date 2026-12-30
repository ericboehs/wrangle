import Foundation

/// One command, not a stack. A later command discards this even when it moves no windows.
public struct WindowUndo: Codable {
    public struct Move: Codable {
        public let pid: Int32, number: Int, before: CGRect, after: CGRect
        public let special: String?

        public init(pid: Int32, number: Int, before: CGRect, after: CGRect, special: String? = nil) {
            self.pid = pid
            self.number = number
            self.before = before
            self.after = after
            self.special = special
        }

        public func matches(pid: Int32, number: Int, frame: CGRect) -> Bool {
            self.pid == pid && self.number == number && after == frame
        }
    }

    public let front: Int32
    public let started: Date
    public var moves: [Move] = []

    private let bundle: String?

    public init(front: Int32, bundle: String? = nil) {
        self.front = front
        self.bundle = bundle
        started = Date()
    }

    /// Called only after resolving the saved PID. Finder started at login can have no launch date.
    public func sameFront(bundle current: String?, launched: Date?) -> Bool {
        guard bundle == nil || bundle == current else { return false }
        if let launched { return launched <= started }
        return bundle == "com.apple.finder"
    }

    private static var file: URL { WindowFrames.file.deletingLastPathComponent().appendingPathComponent("window-undo.json") }

    public static func clear() throws {
        for url in [file, file.appendingPathExtension("done")] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public static func take() throws -> Self {
        let result = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        // A repeated undo must not send Command-Z to the newly restored front app.
        try Data().write(to: file.appendingPathExtension("done"), options: .atomic)
        try FileManager.default.removeItem(at: file)
        return result
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}
