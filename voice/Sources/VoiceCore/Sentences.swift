import Foundation

/// Cuts a stream of 16 kHz mono audio into sentences, from a voice detector's speech probability per chunk.
/// A sentence starts on the first loud chunk (with the half second before it), ends after ~0.8 s of quiet, and
/// is cut at 60 s.
public struct Sentences: Sendable {
    public static let rate = 16_000
    public static let chunk = 4096
    public static let threshold: Float = 0.5
    /// Below this, a chunk counts as quiet (hysteresis).
    public static let quietBelow: Float = 0.35
    /// 3 chunks ≈ 0.77 s.
    public static let quietChunks = 3
    /// 2 chunks ≈ 0.5 s before the speech.
    public static let prerollChunks = 2
    public static let longest = 60 * rate
    /// After a pause a chunk is only quiet when it is also no louder than twice the room before the speech, kept between
    /// these parts of the loudest one. A faint word that the detector misses may still be heard by the recognizer, and it
    /// may be “stop”. Wrongly not quiet costs only the head start.
    static let faint: ClosedRange<Float> = 0.02...0.1

    public enum Event: Equatable, Sendable {
        case started
        /// The first quiet chunk, which may be the end: what was said so far, that chunk included. Nothing is over yet.
        case paused(samples: [Float])
        /// There is more to hear, so what was said before the pause is not all. From a pause to the end without this, all
        /// was quiet.
        case resumed
        /// `started`: the first sample, pre-roll included. `speech`: the first loud chunk.
        case ended(samples: [Float], started: ContinuousClock.Instant, speech: ContinuousClock.Instant,
                   ended: ContinuousClock.Instant)
    }

    private var preroll = [(samples: [Float], at: ContinuousClock.Instant)]()
    private var current: [Float]?
    private var started = ContinuousClock.now
    private var speech = ContinuousClock.now
    private var quiet = 0
    private var paused = false
    private var heard = ContinuousClock.now
    private var loudest: Float = 0
    private var room: Float = 0
    private var floor: Float { min(max(room * 2, loudest * Self.faint.lowerBound), loudest * Self.faint.upperBound) }

    public static let frame = 512
    public enum Hint: Sendable { case start, sound }
    private var tail = [Float]()
    private var still = 0, starts = 0
    /// A 700 ms hesitation plus faint consonants can span 25 whole frames.
    public var settled: Bool { still >= 26 }
    /// Ten 32 ms frames can authorize an opening, never an end of speech.
    public var openingPause: Bool { speaking && paused && quiet > 0 && still >= 10 }

    /// Observe each new piece of filtered microphone audio once, independently of the detector.
    /// Even an incomplete noisy frame vetoes a pending decision. Only feed can confirm a pause.
    public mutating func watch(_ samples: [Float]) -> Hint? {
        guard speaking else { return nil }
        let before = still
        tail += samples
        var sound = false
        while tail.count >= Self.frame {
            if Self.level(Array(tail.prefix(Self.frame))) > floor { still = 0; sound = true }
            else { still += 1 }
            tail.removeFirst(Self.frame)
        }
        if Self.level(tail) > floor { still = 0; sound = true }
        if sound { return .sound }
        guard before < 4, still >= 4, starts < 2, !paused else { return nil }
        starts += 1
        return .start
    }

    public init() {}

    public var speaking: Bool { current != nil }
    /// What has been said so far in this sentence.
    public var sofar: [Float] { current ?? [] }

    /// One chunk, `at` the instant of its first sample.
    public mutating func feed(_ samples: [Float], probability: Float, at: ContinuousClock.Instant) -> [Event] {
        let length = Duration.seconds(Double(samples.count) / Double(Sentences.rate))
        heard = at + length
        guard var sentence = current else {
            guard probability >= Sentences.threshold else {
                preroll.append((samples, at))
                if preroll.count > Sentences.prerollChunks { preroll.removeFirst() }
                return []
            }
            started = preroll.first?.at ?? at
            speech = at
            current = preroll.flatMap(\.samples) + samples
            room = preroll.map { Sentences.level($0.samples) }.min() ?? 0
            preroll = []
            quiet = 0
            paused = false
            loudest = Sentences.level(samples)
            tail = []; still = 0; starts = 0
            return [.started]
        }
        sentence += samples
        quiet = probability < Sentences.quietBelow ? quiet + 1 : probability >= Sentences.threshold ? 0 : quiet
        let calm = probability < Sentences.quietBelow
        var events = [Event]()
        let level = Sentences.level(samples)
        loudest = max(loudest, level)
        if probability >= Self.threshold, level > floor { starts = 0 }
        if paused, !calm || level > floor { events = [.resumed]; paused = false }
        guard quiet >= Sentences.quietChunks || sentence.count >= Sentences.longest else {
            current = sentence
            if calm, !paused { events.append(.paused(samples: sentence)); paused = true }
            return events
        }
        current = nil
        quiet = 0
        return events + [.ended(samples: Array(sentence.prefix(Sentences.longest)), started: started, speech: speech,
                                ended: at + length)]
    }

    /// Ends the sentence before the full quiet, only while all has been quiet since the pause began: then its words are
    /// still those heard at the pause. The quiet stays as pre-roll, so the start of a follow-up is not lost.
    public mutating func finishPause() -> Event? {
        guard paused, (1..<Self.quietChunks).contains(quiet), let samples = current else { return nil }
        let end = heard
        let chunk = Duration.seconds(Double(Self.chunk) / Double(Self.rate))
        preroll = (0..<min(quiet, Self.prerollChunks)).reversed().map { back in
            (Array(samples.dropLast(back * Self.chunk).suffix(Self.chunk)), end - chunk * (back + 1))
        }
        current = nil
        paused = false
        quiet = 0
        return .ended(samples: samples, started: started, speech: speech, ended: end)
    }

    private static func level(_ samples: [Float]) -> Float {
        samples.isEmpty ? 0 : (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    /// The source ended or the session stopped: what was being said is dropped, never acted on half heard.
    public mutating func reset() {
        current = nil
        preroll = []
        quiet = 0
        tail = []; still = 0; starts = 0
    }
}

/// Audio files fed to a test build in place of the microphone, with steps that wait for the session.
public enum Feed: Equatable, Sendable {
    case file(String)
    /// Silence until a question is up, then this long more.
    case question
    /// Silence until nothing runs and no question is up.
    case idle
    /// Silence until something runs.
    case working
    case pause(Double)

    public var isFile: Bool { if case .file = self { true } else { false } }

    /// `--audio` takes a comma-separated list: files, `question`, `idle`, `working`, `pause:SECONDS`.
    public static func parse(_ list: String) throws -> [Feed] {
        try list.split(separator: ",").map { item in
            let item = String(item)
            switch item {
            case "question": return .question
            case "idle": return .idle
            case "working": return .working
            default:
                if item.hasPrefix("pause:") {
                    guard let seconds = Double(item.dropFirst(6)), seconds >= 0, seconds <= 600 else {
                        throw CocoaError(.formatting)
                    }
                    return .pause(seconds)
                }
                guard item.hasPrefix("/") else { throw CocoaError(.fileReadInvalidFileName) }
                return .file(item)
            }
        }
    }

    /// Only the person who launched the app may feed it audio: a regular file of theirs, not a link, that no one
    /// else can write, in a folder no one else can write. Read once, at launch.
    public static func trusted(_ path: String, uid: uid_t = getuid()) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid,
              info.st_mode & (S_IWGRP | S_IWOTH) == 0 else { return false }
        var folder = stat()
        let parent = (path as NSString).deletingLastPathComponent
        guard stat(parent, &folder) == 0 else { return false }
        // A sticky folder (like /tmp) is fine only for files the user owns, which was checked above.
        let sticky = folder.st_mode & S_ISVTX != 0
        return folder.st_uid == uid || folder.st_uid == 0 && sticky
            ? (folder.st_mode & (S_IWGRP | S_IWOTH) == 0 || sticky) : false
    }
}
