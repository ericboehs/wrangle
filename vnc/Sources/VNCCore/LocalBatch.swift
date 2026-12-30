import Foundation

/// What `wrangle do --here` runs on this Mac: the same steps as a VNC batch, plus hiding an app and opening
/// an app or a web address, which a Mac can do itself without a launcher.
public enum LocalPart: Equatable, Sendable {
    case openApp(String)
    case settings(SettingsPage)
    case undoPlacement
    case address(String?, enter: Bool)
    /// In the browser named, or else the default one.
    case openURL(URL, in: String? = nil)
    case hideApp(String)
    /// `by`: how far, as a share of the front window's height; nil for a plain scroll, and to the top or bottom.
    case wheel(WheelMove, by: Double?, number: Int)
    case select(TextSelection, number: Int)
    case place(Placement, number: Int)
    case playback(Playback, app: Playback.Target? = nil)
    case seek(seconds: Int, named: Bool = false)
    case seekTo(Int, play: Bool, named: Bool = false)
    case videoSound(VideoSound, named: Bool = false)
    case choose(MenuChoice)
    /// Steps up to the next opening, and the number of the first one in the whole request.
    case steps([VNCBatchStep], first: Int)
}

public enum WheelMove: String, Sendable {
    case down, up, top, bottom

    /// A scrollbar can prove direction, not an amount or that a long page reached its end.
    public func proven(from before: Double, to after: Double) -> Bool {
        guard (0...1).contains(before), (0...1).contains(after) else { return false }
        return self == .down && after > before || self == .up && after < before
    }

    /// How far a plain scroll goes, and the most one step may, in window heights.
    public static let plain = 2.0 / 3
    public static let most = 10.0

    /// The wheel's turns in pixels, positive up: small ones that add up to the share of the window, or far enough
    /// for a very long page.
    public func turns(by share: Double?, height: Double) -> [Int32] {
        let up = self == .up || self == .top
        if self == .top || self == .bottom { return Array(repeating: up ? 30_000 : -30_000, count: 20) }
        let total = max(1, Int((height * min(share ?? Self.plain, Self.most)).rounded()))
        let count = min(total, max(12, total / 100))
        return (0..<count).map { turn in
            let size = total * (turn + 1) / count - total * turn / count
            return Int32(up ? size : -size)
        }
    }
}

public enum LocalBatch {
    /// Exit code of `this-mac` when its very first step names words that are on the screen nowhere, or in several
    /// places, so that nothing at all was sent. The voice app may then hand the request to the agent.
    public static let unfound: Int32 = 7

    /// The exit status when no app has a name that was to be opened: nothing was opened or sent. It may be something on
    /// the screen, as in "go to billing".
    public static let noApp: Int32 = 8

    /// No press: a choice or unavailable named player the agent cannot resolve.
    public static let unavailable: Int32 = 10

    /// The exit status when a player's button was pressed and nothing shows whether that worked. It is never pressed again.
    public static let unconfirmed: Int32 = 9

    /// After a selection nobody could check, only another selection or a plain copy may follow: a cut, a paste,
    /// typing or anything else would act on what may be the wrong text. `single`: the agent's runs, one step at a
    /// time, cannot see what comes next, so they always stop and the agent looks at the picture first.
    public static func stopsAfterUnchecked(_ rest: [LocalPart], single: Bool) -> Bool {
        single || rest.contains { part in
            switch part {
            case .select: return false
            case .steps(let steps, _):
                return steps.contains { step in
                    if case .key(_, let keysyms) = step.action { return ClipboardKey(keysyms) != .copy }
                    return true
                }
            default: return true
            }
        }
    }

    /// Only an isolated click or app command. Placement is reversible; never
    /// send a click, key or text into an app chosen by sound.
    public static func mayGoBySound(_ parts: [LocalPart]) -> Bool {
        if parts.count == 2, case .openApp = parts[0], case .place = parts[1] { return true }
        return (parts.count == 1 && appToFind(parts[0]) != nil) || loneClick(parts) != nil
    }

    /// The words of a request that is one plain click by its words.
    public static func loneClick(_ parts: [LocalPart]) -> String? {
        guard parts.count == 1, case .steps(let steps, _) = parts[0], steps.count == 1, steps[0].number == nil,
            steps[0].expect == nil, case .click(.says(let words), 1, 1) = steps[0].action
        else { return nil }
        return words
    }

    /// The app a step is about, by the name asked for.
    public static func appToFind(_ part: LocalPart) -> String? {
        switch part {
        case .openApp(let name), .hideApp(let name): name
        default: nil
        }
    }

    /// The app a step opens, or opens an address in, by the name asked for.
    public static func appToOpen(_ part: LocalPart) -> String? {
        switch part {
        case .openApp(let name), .openURL(_, .some(let name)): name
        default: nil
        }
    }

    public static func parse(_ json: String, guarded: Bool = false) throws -> [LocalPart] {
        guard let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)), let list = raw as? [[String: Any]]
        else { throw VNCUsageError("--batch must be a JSON list of steps") }
        guard (1...VNCBatch.maxSteps).contains(list.count) else {
            throw VNCUsageError("--batch takes 1 to \(VNCBatch.maxSteps) steps")
        }
        var parts: [LocalPart] = []
        var secondsLeft = 600
        var pending: [[String: Any]] = []
        func flush(before number: Int) throws {
            guard !pending.isEmpty else { return }
            let data = try JSONSerialization.data(withJSONObject: pending)
            let steps = try VNCBatch.parse(String(decoding: data, as: UTF8.self), asciiOnly: false, typedTab: guarded)
            let first = number - pending.count
            for (offset, step) in steps.enumerated() {
                switch step.action {
                case .type, .key, .click(.says, _, _): continue
                default: throw VNCUsageError("step \(first + offset): on this Mac a step opens, types, presses a key or clicks what the screen says")
                }
            }
            parts.append(.steps(steps, first: first))
            pending = []
        }
        for (index, item) in list.enumerated() {
            if item["action"] as? String == "settings" {
                guard !guarded, list.count == 1, item.count == 2,
                      let page = (item["to"] as? String).flatMap(SettingsPage.init) else {
                    throw VNCUsageError("settings takes one known page, by itself")
                }
                return [.settings(page)]
            }
            if item["action"] as? String == "undo-placement" {
                guard !guarded, list.count == 1, item.count == 1 else {
                    throw VNCUsageError("undo-placement takes one direct local command")
                }
                return [.undoPlacement]
            }
            if item["action"] as? String == "address" {
                guard !guarded, list.count == 1 else { throw VNCUsageError("address takes one direct local command") }
                if item.count == 1 { return [.address(nil, enter: false)] }
                let enter = item["enter"] as? NSNumber
                guard let text = item["text"] as? String, item.count == (enter == nil ? 2 : 3),
                    enter == nil || (CFGetTypeID(enter!) == CFBooleanGetTypeID() && enter == true),
                    !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) }),
                    !text.allSatisfy(\.isWhitespace),
                    !text.filter({ !$0.isWhitespace }).contains(/(?i)^(?!https?:\/\/)[a-z][a-z0-9+.\-]*:/)
                else { throw VNCUsageError("address takes literal text without special URL schemes") }
                return [.address(text, enter: enter != nil)]
            }
            if item["action"] as? String == "choose" {
                guard list.count == 1, item.count == 3, let menu = item["menu"] as? String, let title = item["says"] as? String,
                      let choice = MenuChoice(menu: menu, item: title) else {
                    throw VNCUsageError("choose takes one allowed app menu and one item, in a step by itself")
                }
                return [.choose(choice)]
            }
            if let action = (item["action"] as? String).flatMap(Playback.init) {
                let name = item["app"] as? String
                let app = name == "Apple Music" ? Playback.Target.music : name.flatMap(Playback.Target.init)
                guard item.count == (app == nil ? 1 : 2) else {
                    throw VNCUsageError("play and pause take only an optional app: YouTube, Spotify, Music or the music")
                }
                try flush(before: index + 1)
                parts.append(.playback(action, app: app))
                continue
            }
            var video = item
            let named = video["app"] as? String == "YouTube"
            if named { video.removeValue(forKey: "app") }
            if let sound = try VideoSound.parse(video) {
                guard list.count == 1 else { throw VNCUsageError("video sound must be a single step") }
                parts.append(.videoSound(sound, named: named))
                continue
            }
            if item["action"] as? String == "seek", let number = item["at"] as? NSNumber {
                let play = item["play"] as? NSNumber
                guard list.count == 1, video.count == (play == nil ? 2 : 3),
                    CFGetTypeID(number) != CFBooleanGetTypeID(), let at = number as? Int, (0...Int(Int32.max)).contains(at),
                    play == nil || (at == 0 && CFGetTypeID(play!) == CFBooleanGetTypeID() && play == true)
                else { throw VNCUsageError("seek to a whole time, optionally playing from zero, as a single step") }
                parts.append(.seekTo(at, play: play != nil, named: named))
                continue
            }
            if item["action"] as? String == "seek" {
                guard video.count == 2, let number = item["seconds"] as? NSNumber,
                    CFGetTypeID(number) != CFBooleanGetTypeID(), let seconds = number as? Int,
                    seconds != 0, (-secondsLeft...secondsLeft).contains(seconds) else {
                    throw VNCUsageError("seek takes signed whole seconds, up to 10 minutes per request")
                }
                try flush(before: index + 1)
                secondsLeft -= abs(seconds)
                parts.append(.seek(seconds: seconds, named: named))
                continue
            }
            if item["action"] as? String == "wheel" {
                try flush(before: index + 1)
                guard let to = (item["to"] as? String).flatMap(WheelMove.init) else {
                    throw VNCUsageError("step \(index + 1): wheel goes down, up, top or bottom")
                }
                var by: Double?
                if let raw = item["by"] {
                    guard to == .down || to == .up, let number = raw as? NSNumber,
                        CFGetTypeID(number) != CFBooleanGetTypeID(),
                        number.doubleValue > 0, number.doubleValue <= WheelMove.most
                    else { throw VNCUsageError("step \(index + 1): wheel goes down or up by more than 0, up to 10 windows") }
                    by = number.doubleValue
                }
                parts.append(.wheel(to, by: by, number: index + 1))
                continue
            }
            if item["action"] as? String == "select" {
                try flush(before: index + 1)
                guard let text = TextSelection(fields: item) else {
                    throw VNCUsageError("step \(index + 1): select takes says (and to), or a unit with its number or words")
                }
                parts.append(.select(text, number: index + 1))
                continue
            }
            if item["action"] as? String == "place" {
                try flush(before: index + 1)
                guard let to = (item["to"] as? String).flatMap(Placement.init) else {
                    throw VNCUsageError("step \(index + 1): place takes a window position, such as left-half")
                }
                parts.append(.place(to, number: index + 1))
                continue
            }
            if item["action"] as? String == "hide" {
                try flush(before: index + 1)
                guard let app = item["app"] as? String, !app.isEmpty else {
                    throw VNCUsageError("step \(index + 1): hide takes an app")
                }
                parts.append(.hideApp(app))
                continue
            }
            guard item["action"] as? String == "open" else {
                pending.append(item)
                continue
            }
            try flush(before: index + 1)
            let app = (item["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let app, item["url"] == nil {
                parts.append(.openApp(app))
            } else if let text = item["url"] as? String, let url = URL(string: text), url.host != nil,
                ["http", "https"].contains(url.scheme)
            {
                parts.append(.openURL(url, in: app))
            } else {
                throw VNCUsageError("step \(index + 1): open takes an app or an http(s) url")
            }
        }
        try flush(before: list.count + 1)
        return parts
    }
}
