/// The permissions to control the Mac and to see it, by the names System Settings has for them.
public enum Permission {
    /// macOS 27.3 has no Accessibility under Privacy & Security any more: the same list has another name there.
    public static let control = "Accessibility (or System & App Protection Override)"
    public static let screen = "Screen & System Audio Recording"

    public static func missing(control: Bool, screen: Bool) -> [String] {
        [control ? nil : Self.control, screen ? nil : Self.screen].compactMap { $0 }
    }
}

/// How the app was asked to start. Any program can start it, so nothing here names a program, a script or a folder to
/// run from (see Seal), and only a dry run or a test build takes words to act on.
public struct Launch: Equatable, Sendable {
    public private(set) var chord = "", heard: String?, audio: String?
    public private(set) var speak = true, echoFilter = true, dry = false, direct = false, mouse = false
    public private(set) var carefulClicks = false
    /// The model for the agent, empty for pi's own choice; nil without --agent.
    public private(set) var agent: String?
    public private(set) var thinkAhead = true, earlyOpen = true

    public init(_ args: [String], test: Bool) throws {
        var rest = args[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--no-speak": speak = false
            case "--no-echo-filter": echoFilter = false
            case "--dry-run": dry = true
            case "--agent-direct": direct = true
            case "--no-think-ahead": thinkAhead = false
            case "--no-early-open": earlyOpen = false
            case "--mouse": mouse = true
            case "--careful-clicks": carefulClicks = true
            case "--key", "--agent", "--heard", "--audio":
                guard let value = rest.popFirst() else { throw Refusal("\(flag) needs a value") }
                switch flag {
                case "--key": chord = value
                case "--agent": agent = value
                case "--heard": heard = value
                default: audio = value
                }
            default: throw Refusal("Wrangle Voice does not take \(flag). Start it with `wrangle voice`.")
            }
        }
        guard !chord.isEmpty, agent != nil || !direct, !dry || agent == nil, heard == nil || audio == nil else {
            throw Refusal("Start Wrangle Voice with `wrangle voice`.")
        }
        guard Self.deliberate(chord) else {
            throw Refusal("The shortcut \(chord) could be pressed by accident. "
                + "Use Control or Command with another modifier, such as ctrl+option+space.")
        }
        if audio != nil, !test { throw Refusal("--audio needs a test build: wrangle voice --test-build") }
        if heard != nil, !test, !dry { throw Refusal("--heard needs --dry-run or a test build: wrangle voice --test-build") }
    }

    /// Control or Command and a second modifier. Whoever starts the app picks the shortcut: with `space` or `cmd+c`,
    /// ordinary typing would start a session.
    static func deliberate(_ chord: String) -> Bool {
        let names = ["ctrl": "ctrl", "control": "ctrl", "cmd": "cmd", "command": "cmd", "option": "alt", "alt": "alt",
                     "shift": "shift"]
        let held = Set(chord.lowercased().split(separator: "+").dropLast().compactMap { names[String($0)] })
        return held.count > 1 && (held.contains("ctrl") || held.contains("cmd"))
    }
}
