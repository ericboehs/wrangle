import CoreGraphics
import Foundation

/// A spoken request whose verb the recognizer wrote as another word: “Collect Study Bible” for “Click Study Bible”. Only
/// that one word may be wrong: the rest has to be the whole name of a control, letter for letter.
public struct MisheardClick: Equatable, Sendable {
    /// All that was heard, and the rest of it: what to press.
    public let heard, name: String

    /// Nil unless the first word sounds like “click”, all the rest is `name`, and that is harmless.
    public init?(_ heard: String, clicks name: String) {
        let parts = heard.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, SoundMatch.soundsLikeClick(parts[0]) || parts[0].lowercased() == "good",
            VNCSays.normalize(parts[1].trimmingCharacters(in: Self.ends)) == VNCSays.normalize(name.trimmingCharacters(in: Self.ends)),
            SoundMatch.usable(name), name.filter(\.isLetter).count >= 3, SoundMatch.harmless(name)
        else { return nil }
        self.heard = heard.trimmingCharacters(in: Self.ends)
        self.name = name
    }

    private static let ends = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?"))
}

extension SoundMatch {
    static let click = sounds("click")
    /// Four sounds: one of them may be missing, too many or another consonant (quick, lick, flick, cluck, cleric).
    static let clickAlike = 0.75
    /// Further off, and yet what a recognizer wrote for it.
    static let clickWritten: Set<String> = ["collect", "collects", "collected", "cliques"]
    /// These sound like it too, and are requests or things of their own.
    static let ownWords: Set<String> = [
        "select", "open", "close", "check", "quit", "pick", "clear", "clean", "clip", "kick", "clock", "lock", "link", "like",
        "look", "leak", "crack", "cook", "call", "copy", "cut", "cancel", "kill", "block", "make", "take",
    ]

    /// Whether a word may be “click” as a recognizer heard it. “Click” itself is not: that is a command already.
    public static func soundsLikeClick(_ word: String) -> Bool {
        let word = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard word != "click", !word.isEmpty, word.allSatisfy(\.isLetter), !ownWords.contains(word) else { return false }
        return clickWritten.contains(word) || alike(sounds(word), click) >= clickAlike
    }
}

extension NamedTree {
    /// The one control whose whole name is `query`, for a press that nobody is asked about: nothing in all it says of
    /// itself, its help too, is risky, approves something or is as empty as “Got it”. A twin counts, also a covered one.
    public func plain(_ query: String, rows: Bool) -> Result<Int, PressDecline> {
        let index: Int
        switch press(query, rows: rows) {
        case .turnedOff: return .failure(.disabled)
        case .mouse(let why): return .failure(why)
        case .target(.press(let control)):
            let said = texts(of: control)
            guard !FocusGuard.isGeneric(said) else { return .failure(.generic) }
            guard said.allSatisfy(SoundMatch.harmless) else { return .failure(.risky) }
            index = control
        case .target(.select(let row, _)):
            // Not the rest of the row, which may hold a message.
            let named = within(row).filter { nodes[$0].shown != nil && Self.match(query, anyOf: nodes[$0].names) == .exact }
            guard named.flatMap({ label(of: $0, byHelp: true) }).allSatisfy(SoundMatch.harmless) else { return .failure(.risky) }
            index = row
        }
        return nodes[index].shown == nil ? .failure(.covered) : .success(index)
    }

    /// An icon the agent found by name, not by printed words. Only a native toolbar button with
    /// that exact name on the button itself, never a row, its help, or a web page's toolbar.
    public func toolbarButton(_ query: String) -> Result<Int, PressDecline> {
        plain(query, rows: false).flatMap { index in
            guard nodes[index].role == "AXButton", nodes[index].names.contains(where: {
                $0.caseInsensitiveCompare(query) == .orderedSame
            }), ancestors(of: index).contains(where: { nodes[$0].role == "AXToolbar" }) else { return .failure(.kind) }
            return .success(index)
        }
    }

    /// The same for a click whose verb was misheard. `groups`: see `spokenNames`. Something with all the words heard in its
    /// name, such as Quick Look, may be what was meant.
    public func plain(_ click: MisheardClick, groups: Bool) -> Result<Int, PressDecline> {
        guard !nodes.contains(where: { $0.shown != nil && Self.match(click.heard, anyOf: $0.names + [$0.help]) != nil })
        else { return .failure(.otherWords) }
        guard spokenNames(groups: groups).contains(where: { Self.isWhole(click.name, $0) }) else { return .failure(.noName) }
        let target = plain(click.name, rows: true)
        // A mistaken “go to” can only select a native list row. Never activate a button,
        // or accept a token, sound or number substitution for the row's actual name.
        if click.heard.lowercased().hasPrefix("good ") {
            guard case .success(let row) = target, nodes[row].role == "AXRow",
                  written(click.name, in: row).caseInsensitiveCompare(click.name) == .orderedSame
            else { return .failure(.noName) }
        }
        return target
    }

    /// The control's name as it is written there.
    public func written(_ query: String, in index: Int) -> String {
        within(index).first { nodes[$0].shown != nil && Self.match(query, anyOf: nodes[$0].names) == .exact }
            .map { name(of: $0, for: query) } ?? query
    }
}

extension PressRules {
    /// The part of the picture whose text is read for a press of the agent's, in pixels: as wide as the picture, and with
    /// room above and below, so that no line at the control is cut. `box`: the control, in points from the picture's corner.
    public static func surroundings(of box: CGRect, scale: Double, width: Int, height: Int) -> Framebuffer.Rect? {
        let step = max(1, Int(scale.rounded(.up)))
        let top = max(0, Int((box.minY - 24) * scale)) / step * step
        let bottom = Int((box.maxY + 24) * scale)
        return Framebuffer.Rect(x: 0, y: top, width: width, height: (bottom - top + step - 1) / step * step)
            .clipped(width: width, height: height)
    }
}
