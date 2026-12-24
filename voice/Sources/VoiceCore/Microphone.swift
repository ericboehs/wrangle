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

    /// Which microphone to open, use or close next. The one with voice processing is wanted, as only it allows a
    /// spoken yes, but macOS may take many seconds over it: a plain one then listens until it is there.
    public struct Opening: Equatable, Sendable {
        public enum Kind: Sendable { case processed, plain }
        public enum State: Equatable, Sendable {
            case none, opening(since: Instant)
            /// It runs, but no sound has come yet.
            case silent(since: Instant)
            case sounding, failed
        }
        /// `again`: nothing opened, or nothing is heard from what did.
        public enum Step: Equatable, Sendable { case open(Kind), use(Kind), close(Kind), again }

        /// Voice processing has this long until its first sound before a plain microphone fills in.
        public static let patience = Duration.seconds(2)
        /// An opening that takes longer than this is given up.
        public static let longest = Duration.seconds(30)

        private var began: Instant
        private let voiceProcessing: Bool
        private var tried = false

        /// `began`: nothing is opened before it.
        public init(began: Instant = .now, voiceProcessing: Bool = true) {
            self.began = began; self.voiceProcessing = voiceProcessing
        }

        /// The one in use is being started again: it has the same time as at first.
        public mutating func again(now: Instant = .now) { began = now }

        /// Nothing will come of it any more.
        public static func hopeless(_ state: State, now: Instant = .now) -> Bool {
            switch state {
            case .none, .failed: true
            case let .opening(since): now - since > longest
            case let .silent(since): now - since > Health.settle
            case .sounding: false
            }
        }

        /// `settled`: nobody speaks and no question is up, so nothing is lost by changing over.
        public mutating func step(processed: State, plain: State, using: Kind?, settled: Bool,
                                  now: Instant = .now) -> Step? {
            switch using {
            case .processed:
                return plain == .none ? nil : .close(.plain)
            case .plain:
                if processed == .sounding { return settled ? .use(.processed) : nil }
                return processed != .none && Opening.hopeless(processed, now: now) ? .close(.processed) : nil
            case nil:
                guard now >= began else { return nil }
                if processed == .sounding { return .use(.processed) }
                if plain == .sounding { return .use(.plain) }
                if voiceProcessing, !tried {
                    tried = true
                    return .open(.processed)
                }
                let lost = Opening.hopeless(processed, now: now)
                if plain == .none { return lost || now - began > Opening.patience ? .open(.plain) : nil }
                return lost && Opening.hopeless(plain, now: now) ? .again : nil
            }
        }
    }

    public enum AfterChange: Equatable, Sendable { case keep, restart, reopen }

    /// What to do when macOS says an engine's configuration changed. Voice processing causes that itself while it
    /// sets up: an engine that still runs as it was made is kept, and one that was only stopped, with the same devices,
    /// is started again rather than made anew, which would set voice processing up all over. Twice at most.
    public static func afterChange(running: Bool, unchanged: Bool, sameDevices: Bool, restarts: Int) -> AfterChange {
        if running, unchanged { return .keep }
        return sameDevices && restarts < 2 ? .restart : .reopen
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

        /// Opened three times or more lately.
        public var struggling: Bool { reopened.count >= 3 }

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
        public func clear() { at.withLock { $0 = nil } }
        public var last: Instant? { at.withLock { $0?.last } }
        /// Sound really arrives: for a moment by now, and still. One buffer may come from an engine about to stop.
        public func steady(now: Instant = .now) -> Bool {
            guard let (first, last) = at.withLock({ $0 }) else { return false }
            return last - first >= .milliseconds(200) && now - last < .milliseconds(500)
        }
    }
}
