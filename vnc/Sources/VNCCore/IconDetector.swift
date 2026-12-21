import Darwin
import Foundation

/// One icon box from the optional external detector, in framebuffer pixels with the origin at the
/// top-left. The detector prints JSON `[{"bbox":[x,y,w,h],"score":0.9}, ...]`.
public struct DetectorBox: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int
    public var score: Double

    public init(x: Int, y: Int, w: Int, h: Int, score: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.score = score
    }

    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
}

extension DetectorBox: Decodable {
    private enum CodingKeys: String, CodingKey {
        case bbox, score
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let bbox = try container.decode([Double].self, forKey: .bbox)
        guard bbox.count == 4 else {
            throw DecodingError.dataCorruptedError(
                forKey: .bbox, in: container, debugDescription: "bbox must have four numbers")
        }
        let score = try container.decode(Double.self, forKey: .score)
        guard bbox.allSatisfy(\.isFinite), score.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .bbox, in: container, debugDescription: "bbox and score must be finite")
        }
        x = Int(bbox[0].rounded())
        y = Int(bbox[1].rounded())
        w = Int(bbox[2].rounded())
        h = Int(bbox[3].rounded())
        guard w > 0, h > 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .bbox, in: container, debugDescription: "bbox width and height must be positive")
        }
        self.score = score
    }
}

public enum DetectorError: Error, Equatable, CustomStringConvertible {
    case launchFailed(String)
    case timedOut(TimeInterval)
    case exited(Int32, String)
    case invalidOutput(String)

    public var description: String {
        switch self {
        case .launchFailed(let message):
            return "could not start detector: \(message)"
        case .timedOut(let seconds):
            return "timed out after \(String(format: "%.1f", seconds))s"
        case .exited(let status, let stderr):
            let detail = stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return detail.isEmpty ? "exited with status \(status)" : "exited with status \(status): \(detail)"
        case .invalidOutput(let message):
            return "invalid JSON output: \(message)"
        }
    }
}

/// Runs an external icon detector command with a deadline and parses its JSON stdout. The command
/// receives the framebuffer PNG path as its last argument.
public enum IconDetector {
    public static let defaultTimeout: TimeInterval = 10

    public static func parse(_ data: Data) throws -> [DetectorBox] {
        do {
            return try JSONDecoder().decode([DetectorBox].self, from: data)
        } catch {
            throw DetectorError.invalidOutput(error.localizedDescription)
        }
    }

    public static func run(
        command: String, imagePath: String, timeout: TimeInterval = defaultTimeout
    ) throws -> [DetectorBox] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec \(command) \"$1\"", "sh", imagePath]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw DetectorError.launchFailed(error.localizedDescription)
        }
        // The parent must drop its copies of the write ends or reading stdout waits forever.
        stdout.fileHandleForWriting.closeFile()
        stderr.fileHandleForWriting.closeFile()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            let grace = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < grace {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            stdout.fileHandleForReading.closeFile()
            stderr.fileHandleForReading.closeFile()
            throw DetectorError.timedOut(timeout)
        }
        process.waitUntilExit()

        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            let message = String(data: errorOutput, encoding: .utf8) ?? ""
            throw DetectorError.exited(process.terminationStatus, message)
        }
        return try parse(output)
    }

    /// Never throws: on any failure returns no boxes and a one-line note for stderr, so observe can
    /// fall back to Vision-only.
    public static func runOrFallback(
        command: String, imagePath: String, timeout: TimeInterval = defaultTimeout
    ) -> (boxes: [DetectorBox], note: String?) {
        do {
            return (try run(command: command, imagePath: imagePath, timeout: timeout), nil)
        } catch {
            let reason = "\(error)".split(whereSeparator: \.isNewline).joined(separator: " ")
            return ([], "note: icon detector failed (\(reason)); using Vision only")
        }
    }
}
