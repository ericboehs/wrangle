import Foundation

/// What a click of the agent's picks in an open menu, put as a reason to ask. Whether the user's own words already
/// answer it is for the agent's guard, which has them: they never come here. Kept apart from the window list and
/// Accessibility so it can be tested.
public enum OpenMenu {
    /// macOS puts every native menu here: context menus, those of the menu bar and of pop-up buttons.
    public static let layer = 101

    private static let owners: Set<String> = ["AXMenuBar", "AXMenuBarItem", "AXPopUpButton", "AXMenuButton", "AXComboBox"]

    /// One element under the pointer or around it, nearest first.
    public struct Node: Equatable, Sendable {
        public var role: String?
        public var name: String?
        public var enabled: Bool
        public init(_ role: String?, name: String? = nil, enabled: Bool = true) {
            self.role = role
            self.name = name
            self.enabled = enabled
        }
    }

    public enum Answer: Equatable, Sendable {
        /// Nothing about a menu: the other checks judge the click.
        case none
        case ask(String)
        case refuse(String)
    }

    /// `chain`: the element under the click and those around it, nil when nothing answers. `window`: the number of
    /// the window the app in front has there on the menus' layer, nil when none. `lines`: what the screen reads there.
    /// `after`: the agent's last click was a right click, so what is no native menu may be one the page draws. `said`:
    /// what the control there says of itself, for such a one.
    public static func answer(chain: [Node]?, window: Int?, lines: [String], after: Bool, said: [String],
                              finder: Bool) -> Answer {
        let menu = chain?.firstIndex { $0.role == "AXMenu" }
        if let window {
            guard let chain else { return .refuse("that menu cannot be read") }
            // Lists that complete what is typed float as high as menus do.
            // One that a right click did not open and that says whose it is: the menu bar's, a pop-up button's. The
            // agent's other checks judge those, as before.
            if let menu, !after, chain.contains(where: { owners.contains($0.role ?? "") }) {
                guard chain[..<menu].first(where: { $0.role == "AXMenuItem" })?.enabled == true else {
                    return .refuse("that menu item is turned off or unreadable")
                }
                return .none
            }
            if let menu { return native(chain, menu: menu, window: window, lines: lines, finder: finder) }
        } else if menu != nil, chain?.contains(where: { $0.role == "AXWebArea" }) == false {
            return .refuse("accessibility tells of a menu that is not on the screen")
        }
        // The menu bar at the top of the screen, not what a page calls one.
        let bar = chain?.contains { $0.role == "AXMenuBarItem" } == true && chain?.contains { $0.role == "AXWebArea" } == false
        guard after, !bar else { return .none }
        return page(said: said, lines: lines)
    }

    private static func native(_ chain: [Node], menu: Int, window: Int, lines: [String], finder: Bool) -> Answer {
        let unreadable = Answer.refuse("the name of that menu item cannot be read")
        guard let item = chain[..<menu].first(where: { $0.role == "AXMenuItem" }) else { return unreadable }
        let above = chain[menu...].filter { $0.role == "AXMenuItem" }.reversed()
        let path = (Array(above) + [item]).map { $0.name ?? "" }
        guard path.allSatisfy({ !letters($0).isEmpty }) else { return unreadable }
        let lines = FocusGuard.nonBlank(lines)
        guard !lines.isEmpty else { return .refuse("the menu item cannot be read on the screen") }
        guard lines.allSatisfy({ agrees(path.last!, $0) }) else {
            return .refuse("the screen and accessibility name that menu item differently")
        }
        guard item.enabled else { return .refuse("that menu item is turned off") }
        guard !finder || !path.contains(where: opens) else {
            return .refuse("no Open in Finder: it opens the selected file")
        }
        return .ask(reason(path, window: window))
    }

    private static func page(said: [String], lines: [String]) -> Answer {
        let names = FocusGuard.nonBlank(said), lines = FocusGuard.nonBlank(lines)
        guard let name = names.first else {
            return lines.isEmpty ? .refuse("what that would pick in a menu cannot be read") : .ask(reason([lines.joined(separator: " ")]))
        }
        guard let line = lines.first else { return .ask(reason([name])) }
        if let both = names.first(where: { name in lines.contains { agrees(name, $0) } }) { return .ask(reason([both])) }
        return .ask("it picks something in a menu that reads \"\(FocusGuard.quote(line))\" on the screen and "
            + "\"\(FocusGuard.quote(name))\" by accessibility (#\(FocusGuard.tag([line, name])))")
    }

    private static func opens(_ name: String) -> Bool {
        name.range(of: #"\bopen\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether a submenu with this frame is on the screen: a closed one still tells of a frame, but has no window.
    public static func shows(_ submenu: CGRect, beside menu: Int, windows: [(number: Int, box: CGRect)]) -> Bool {
        !submenu.isEmpty && windows.contains { $0.number != menu && $0.box.contains(CGPoint(x: submenu.midX, y: submenu.midY)) }
    }

    // MARK: The reason

    /// `it picks "Move To" > "Archive" in a menu (#tag)`: the guard reads this form (agent_menus.rb), so it changes
    /// there too. A name too long to quote whole gets another form, which the guard always puts to the user. The tag
    /// covers the menu's window as well: a yes is for the menu that was open, not for one alike of another row.
    public static func reason(_ path: [String], window: Int? = nil) -> String {
        let path = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let names = path.map { "\"\(FocusGuard.quote($0))\"" }.joined(separator: " > ")
        let long = path.contains { $0.unicodeScalars.count > FocusGuard.quoteLimit }
        return "it picks \(long ? "what starts with " : "")\(names) in a menu (#\(FocusGuard.tag(path + (window.map { ["window \($0)"] } ?? []))))"
    }

    /// Whether a reason is one of these. A yes to one is for that menu and nothing under it.
    public static func isPick(_ reason: String) -> Bool { reason.hasPrefix("it picks ") && reason.contains(" in a menu ") }

    // MARK: What the screen says

    /// A menu has its own window, often outside the focused window. Read its pixels in isolation;
    /// at display size Vision can lose a short item or join it to the document behind the menu.
    public static func area(_ box: CGRect, display: CGRect, scale: Double) -> Framebuffer.Rect? {
        let shown = box.intersection(display)
        guard !shown.isEmpty else { return nil }
        let pixels = shown.offsetBy(dx: -display.minX, dy: -display.minY)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        return .init(x: Int(pixels.minX), y: Int(pixels.minY), width: Int(pixels.width), height: Int(pixels.height))
    }

    /// Whether a line of the screen is an item of that name, read with its shortcut, check mark or arrow. A letter in
    /// ten may be misread, but no digit.
    static func agrees(_ name: String, _ line: String) -> Bool {
        let wanted = letters(name)
        let read = line.split(whereSeparator: \.isWhitespace).map(String.init)
        for first in 0...1 {
            for last in 0...2 where first + last < max(1, read.count) {
                guard (read.prefix(first) + read.suffix(last)).allSatisfy(isMark) else { continue }
                let rest = letters(read.dropFirst(first).dropLast(last).joined())
                if rest == wanted { return true }
                if rest.filter(\.isNumber) == wanted.filter(\.isNumber), distance(rest, wanted) <= wanted.count / 10 { return true }
            }
        }
        return false
    }

    /// Not a word: "⌘W", also when read as "XW", or the "v" of a check mark.
    private static func isMark(_ text: String) -> Bool {
        text.count == 1 || (text.count <= 5 && !text.contains(where: \.isLowercase))
    }

    /// Letters and digits, those that look alike as one.
    private static func letters(_ text: String) -> [Character] {
        text.precomposedStringWithCompatibilityMapping.lowercased().compactMap { char in
            if "il1|".contains(char) { return "l" }
            return char == "0" ? "o" : char.isLetter || char.isNumber ? char : nil
        }
    }

    private static func distance(_ one: [Character], _ other: [Character]) -> Int {
        guard abs(one.count - other.count) <= other.count / 10 else { return Int.max }
        var row = Array(0...other.count)
        for (i, char) in one.enumerated() {
            var previous = row
            row[0] = i + 1
            for (j, theirs) in other.enumerated() {
                row[j + 1] = min(previous[j + 1] + 1, row[j] + 1, previous[j] + (char == theirs ? 0 : 1))
            }
            previous = row
        }
        return row.last!
    }

    // MARK: Keys

    /// A key of the agent's while a native menu is open would pick or move in it unseen. Escape alone goes, as a
    /// request to the menu to close and not as a key: Wrangle Voice takes that one as its own stop.
    public static func closes(_ keysyms: [UInt32]) -> Bool { keysyms == [Keysyms.escape] }

    public static let noKeys = "nothing was pressed: a menu is open, and keys would pick in it unseen; click an item by its words, or press escape to close it"
}
