import Foundation

/// Where each window was before it was last moved, for "restore". Only frames are kept.
public enum WindowFrames {
    static var file: URL {
        let home = ProcessInfo.processInfo.environment["WRANGLE_HOME"] ?? NSHomeDirectory() + "/.wrangle"
        return URL(fileURLWithPath: home).appendingPathComponent("window-frames.json")
    }

    public static func load() -> [String: CGRect] {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: CGRect].self, from: data) else { return [:] }
        return saved
    }

    /// Which of the minimized windows "restore" brings back: the one minimized last by request, unless a window was
    /// placed since; else any, when the window in front has no earlier place to go back to. Nil: move that one.
    public static func toBringBack(_ minimized: [CGRect?], lastAway: CGRect?, placed: Bool) -> Int? {
        if let lastAway, let index = minimized.firstIndex(where: { $0.map { same($0, lastAway) } ?? false }) { return index }
        return placed || minimized.isEmpty ? nil : 0
    }

    /// Accessibility and the window list may differ by a rounding.
    public static func same(_ one: CGRect, _ two: CGRect) -> Bool {
        abs(one.minX - two.minX) < 3 && abs(one.minY - two.minY) < 3
            && abs(one.width - two.width) < 3 && abs(one.height - two.height) < 3
    }

    /// Windows come and go: nothing old is worth keeping, only `key`, which was just written.
    static func trimmed(_ frames: [String: CGRect], keeping key: String) -> [String: CGRect] {
        frames.count > 40 ? frames.filter { $0.key == key } : frames
    }

    public static func save(_ frames: [String: CGRect], keeping key: String) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(trimmed(frames, keeping: key)).write(to: file, options: .atomic)
    }
}
