import Foundation
import Synchronization

/// The rules about the microphone that need no microphone to test.
public enum Microphone {
    public typealias Instant = ContinuousClock.Instant

    /// When a buffer's first sample was captured, from how long ago the hardware says it was. Nil: drop the buffer.
    /// It is never stamped "now" for want of a better time, which would make old sound look newer than a question.
    public static func captured(ago: Double?, now: Instant) -> Instant? {
        guard let ago, ago.isFinite, ago > -0.5, ago < 5 else { return nil }
        return now - .seconds(max(0, ago))
    }

    /// Frames to make room for in one buffer: the most the audio unit says it hands over, never less than the device's
    /// own buffer or 4096. A larger buffer than this would be lost.
    public static func room(device: UInt32?, unit: UInt32?) -> Int {
        Int(min(max(device ?? 0, unit ?? 0, 4096), 65_536))
    }

    /// Whether to open the microphone, use it, or start over.
    public struct Opening: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case none, opening(since: Instant)
            /// It runs, but no sound has come yet.
            case silent(since: Instant)
            case sounding, failed
        }
        /// `again`: it did not open, or nothing is heard from it.
        public enum Step: Equatable, Sendable { case open, use, again }

        /// An opening that takes longer than this is given up.
        public static let longest = Duration.seconds(30)

        private let began: Instant

        /// `began`: nothing is opened before it.
        public init(began: Instant = .now) { self.began = began }

        public func step(_ state: State, using: Bool, now: Instant = .now) -> Step? {
            guard !using, now >= began else { return nil }
            switch state {
            case .none: return .open
            case .sounding: return .use
            case .failed: return .again
            case let .opening(since): return now - since > Opening.longest ? .again : nil
            case let .silent(since): return now - since > Health.settle ? .again : nil
            }
        }
    }

    /// A process taking audio input, as CoreAudio lists it. `devices`: how many input devices it uses. Some
    /// background helpers (Rogue Amoeba's arkaudiod) keep input running without any: they are no call.
    public struct Recorder: Equatable, Sendable {
        public let name: String
        public let running, ours: Bool
        public let devices: Int

        public init(name: String, running: Bool, ours: Bool, devices: Int) {
            self.name = name; self.running = running; self.ours = ours; self.devices = devices
        }

        public var takesTheMicrophone: Bool { running && !ours && devices > 0 }
    }

    /// How many input devices each process uses, when CoreAudio may fail to say. A failed query keeps the last
    /// answer, or counts as a call if there was none, but only `patience` times in a row (about as many seconds):
    /// one that never succeeds must not pause the session for good.
    public struct Devices: Sendable {
        public static let patience = 5
        private var known = [UInt32: (count: Int, failures: Int)]()

        public init() {}

        /// `count`: nil when the query failed.
        public mutating func count(_ process: UInt32, _ count: Int?) -> Int {
            if let count {
                known[process] = (count, 0)
                return count
            }
            var last = known[process] ?? (1, 0)
            last.failures += 1
            known[process] = last
            return last.failures > Devices.patience ? 0 : last.count
        }

        /// Forgets processes that are gone: CoreAudio may use their numbers again.
        public mutating func keep(_ processes: [UInt32]) {
            let there = Set(processes)
            known = known.filter { there.contains($0.key) }
        }
    }

    /// Whether sound still arrives, and how often the microphone may be opened again before giving up.
    public struct Health: Sendable {
        public static let silence = Duration.seconds(2)
        /// A microphone just opened has this long for its first sound.
        public static let settle = Duration.seconds(4)
        public static let tries = 6
        public static let window = Duration.seconds(60)

        private var opened: Instant
        private var reopened = [Instant]()

        public init(opened: Instant = .now) { self.opened = opened }

        public func silent(last: Instant?, now: Instant = .now) -> Bool {
            guard let last, last >= opened else { return now - opened > Health.settle }
            return now - last > Health.silence
        }

        /// It has just opened, or macOS says something about it changed: its next sound may take a while. A change
        /// before any sound came gives no more time, so repeated ones cannot put the check off for ever.
        public mutating func settling(last: Instant?, now: Instant = .now) {
            if let last, last >= opened { opened = now }
        }

        /// Opening took a while itself: the time for its first sound counts from here.
        public mutating func started(now: Instant = .now) { opened = now }

        /// Counts one more opening. False: too many of them lately.
        public mutating func reopen(now: Instant = .now) -> Bool {
            reopened = reopened.filter { now - $0 < Health.window }
            guard reopened.count < Health.tries else { return false }
            reopened.append(now)
            opened = now
            return true
        }
    }

    /// When buffers came, written on the audio thread.
    public final class Beat: Sendable {
        private let at = Mutex<(first: Instant, last: Instant)?>(nil)
        public init() {}
        public func beat(_ now: Instant = .now) { at.withLock { $0 = ($0?.first ?? now, now) } }
        public var last: Instant? { at.withLock { $0?.last } }
        /// Sound really arrives: more than one buffer by now, and still.
        public func steady(now: Instant = .now) -> Bool {
            guard let (first, last) = at.withLock({ $0 }) else { return false }
            return last - first >= .milliseconds(5) && now - last < .milliseconds(500)
        }
    }
}
