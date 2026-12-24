import Foundation

/// Where each app's window was before it was last moved, for "restore". Only frames are kept.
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

    public static func save(_ frames: [String: CGRect]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Apps come and go: nothing old is worth keeping.
        let kept = frames.count > 40 ? [:] : frames
        try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
    }
}
