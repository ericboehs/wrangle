import Foundation

/// What the Mac itself played for a while, as far as it matters to a spoken yes.
public enum Sound: Equatable, Sendable {
    case quiet
    /// The name of an app that had its sound output running.
    case playing(String)
    /// Nobody looked, or not closely enough: never taken for quiet.
    case unknown

    public static let callBundle = "com.apple.avconferenced"

    public static func callClient(_ bundle: String?) -> Bool {
        ["com.apple.FaceTime", "com.apple.mobilephone", "com.apple.ScreenContinuity"].contains(bundle)
    }

    /// The system relay may leave its output running for days. Even an all-zero tap (possible
    /// without permission) cannot clear a running client or a live input.
    public static func call(_ bundle: String, path: String?, input: Bool?, client: Bool?, heard: Bool?) -> Sound {
        guard let path else { return .unknown }
        guard bundle == callBundle, path == "/usr/libexec/avconferenced" else { return .playing("Another app") }
        guard let input, let client, let heard else { return .unknown }
        return input || client || heard ? .playing("a call") : .quiet
    }

    public static func displayName(_ name: String?) -> String {
        guard let name, !name.isEmpty, name.wholeMatch(of: /[\w-]+(?:\.[\w-]+)+/) == nil else { return "Another app" }
        return name
    }

    /// Whether this program only passes on what others play, and keeps an output open for it even in silence (as
    /// SoundSource's helper does). The one that plays is seen by itself, also when it plays into such a program.
    public static func passesOn(_ bundle: String?) -> Bool {
        ["com.rogueamoeba.arkaudiod", "com.rogueamoeba.soundsource", "com.bitgapp.eqmac",
         "com.bearisdriving.bgm.app"].contains(bundle?.lowercased())
    }
}

/// What was playing, looked at again and again while a question is up. A yes counts only if every look from the
/// question to the end of the yes found nothing, with no gap between them that a "yes" could hide in.
public struct SoundLog: Sendable {
    public typealias Instant = ContinuousClock.Instant

    /// From the start of one look to the end of the next: each app was looked at within it, usually twice as often.
    public static let gap = Duration.milliseconds(500)

    private var looks = [(sound: Sound, began: Instant, ended: Instant)]()

    public init() {}

    public var last: Sound { looks.last?.sound ?? .unknown }

    /// A look takes a while itself, and nobody knows when in it each app was asked.
    public mutating func note(_ sound: Sound, began: Instant, ended: Instant) {
        looks.append((sound, began, ended))
    }

    public func during(_ from: Instant, _ to: Instant) -> Sound {
        // One that had begun by the end may have seen what played before it.
        let looks = looks.filter { $0.ended >= from && $0.began <= to }
        for look in looks { if case .playing = look.sound { return look.sound } }
        guard looks.allSatisfy({ $0.sound == .quiet }) else { return .unknown }
        var covered = from
        for look in looks {
            guard look.ended - covered <= SoundLog.gap else { return .unknown }
            covered = max(covered, look.began)
        }
        return to - covered <= SoundLog.gap ? .quiet : .unknown
    }
}
