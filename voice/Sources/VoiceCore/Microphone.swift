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

    /// Opens with voice processing, or without it when that fails. `echoFree`: a spoken yes may count.
    public static func open<Opened>(_ attempt: (_ voiceProcessing: Bool) throws -> (Opened, processed: Bool)) throws
        -> (Opened, echoFree: Bool) {
        if let (opened, processed) = try? attempt(true) { return (opened, processed) }
        return (try attempt(false).0, false)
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

    /// When the last buffer came, written on the audio thread.
    public final class Beat: Sendable {
        private let at = Mutex<Instant?>(nil)
        public init() {}
        public func beat(_ now: Instant = .now) { at.withLock { $0 = now } }
        public var last: Instant? { at.withLock { $0 } }
    }
}
