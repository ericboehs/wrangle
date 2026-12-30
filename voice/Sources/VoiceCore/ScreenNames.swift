import CoreGraphics
import Foundation

/// The names of the controls in the front window, for the recognizers to expect. Pure: the app reads the elements.
/// They are only ever in memory.
public enum ScreenNames {
    /// How long one reading may take, how many elements it looks at, and how many names come of it.
    public static let budget = Duration.milliseconds(150)
    public static let elements = 1500
    public static let most = 150
    static let longest = 30
    static let words = 3

    /// Password managers are not read at all: AgentGuard::STORES (lib/wrangle/agent_guard.rb), which
    /// test/voice_command_test.rb compares with this.
    static let stores: Set<String> = [
        "1password", "1password 7", "passwords", "keychain access", "bitwarden", "keepassxc", "authy",
        "authy desktop", "dashlane", "enpass", "lastpass", "proton pass", "keeper password manager",
        "strongbox", "secrets", "com.1password.1password", "com.agilebits.onepassword7",
        "com.apple.passwords", "com.apple.keychainaccess", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
        "com.authy.authy-mac", "com.dashlane.dashlanephonefinal", "in.sinew.enpass-desktop",
        "com.lastpass.lastpassmacdesktop", "me.proton.pass.electron", "com.keepersecurity.passwordmanager",
        "com.markmcguill.strongbox", "com.outercorner.secrets",
    ]
    private static let plainStores = Set(stores.map(plain))

    private static func plain(_ name: String) -> String {
        var name = name.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name
    }

    /// Whether the app may be read. One that cannot be told is not.
    public static func mayRead(app: String?, bundle: String?) -> Bool {
        guard let app, let bundle, !app.isEmpty, !bundle.isEmpty else { return false }
        return !plainStores.contains(plain(app)) && !plainStores.contains(plain(bundle))
    }

    /// Looking outside the front app requires the sealed block list as well as the local name rules.
    public static func maySearch(_ app: String, file: String, bundle: String, rules: EarlyDestinations) -> Bool {
        [app, file].allSatisfy { name in
            mayRead(app: name, bundle: bundle) && rules.allows(name, bundle: bundle) && !Risk.App(name: name, bundle: bundle).terminal
        }
    }

    /// An element as the app reads it, without its value.
    public struct Element: Sendable {
        public var role, subrole: String
        public var title, description: String
        public var frame: CGRect
        public var hidden: Bool

        public init(role: String, subrole: String = "", title: String = "", description: String = "",
                    frame: CGRect = .zero, hidden: Bool = false) {
            self.role = role; self.subrole = subrole; self.title = title; self.description = description
            self.frame = frame; self.hidden = hidden
        }
    }

    static let controls: Set<String> = [
        "AXButton", "AXLink", "AXTab", "AXRadioButton", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem",
        "AXDisclosureTriangle", "AXSwitch", "AXToggle",
    ]
    /// Where a list is one, its rows are controls; in a web page they are a table of its text.
    static let rows: Set<String> = ["AXRow", "AXCell"]
    /// What the user writes or reads: never its value, nor anything in it.
    static let writing: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXDateField"]

    /// What an element is in: the control it may name, a web page, and the part of the window that shows.
    private struct Place { var control: Int?; var web = false; var clip = CGRect.infinite }

    /// Where a group's label may be a message: apps that show little else.
    public static func hasMessages(app: String?, bundle: String?) -> Bool { Risk.App(name: app ?? "", bundle: bundle ?? "").chat }

    /// Reads the tree under `roots`, breadth first, until there are enough elements or `expired`. `read` gives nil when
    /// the app did not answer. `groups`: a labelled group counts too, as a Catalyst app gives the items of a sidebar;
    /// never on a web page. `text`, a value, is only asked for where a plain text is all that names a control.
    public static func names<Node>(
        under roots: [Node], groups: Bool = true, rowsOnly: Bool = false, expired: () -> Bool,
        read: (Node) -> (element: Element, children: [Node])?, text: (Node) -> String?
    ) -> [String] {
        var found: [String?] = []
        var nativeRows = [Int]()
        var queue = roots.map { ($0, Place()) }
        var next = 0
        while next < queue.count, next < elements, !expired() {
            var (node, place) = queue[next]
            next += 1
            guard let (element, children) = read(node), !element.hidden, element.subrole != "AXSecureTextField",
                  !writing.contains(element.role) else { continue }
            let shows = !element.frame.isEmpty && element.frame.intersects(place.clip)
            let isRow = rows.contains(element.role) && !place.web
            // Rows out of sight are many. Menus in the bar have no window around them.
            if rows.contains(element.role), !shows { continue }
            if ["AXWindow", "AXScrollArea", "AXSheet"].contains(element.role), shows {
                place.clip = place.clip.intersection(element.frame)
            }
            if element.role == "AXWebArea" { place.web = true }
            if controls.contains(element.role) || (isRow && place.control == nil) {
                let name = [element.title, element.description].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if shows {
                    if rowsOnly, element.role == "AXRow" { nativeRows.append(found.count) }
                    found.append(name)
                    place.control = found.count - 1
                } else { place.control = nil }
            } else if element.role == "AXGroup", groups, shows, !place.web, place.control == nil {
                found.append(element.title.isEmpty ? element.description : element.title)
            } else if element.role == "AXStaticText", let control = place.control, found[control] == nil, shows {
                // Only the first text of a row or a button without a title: what follows may be a message.
                found[control] = text(node)
            }
            // The titles in the menu bar, not what the menus hold.
            if element.role == "AXMenuBarItem" { continue }
            queue += children.map { ($0, place) }
        }
        return rowsOnly ? nativeRows.compactMap { found[$0] } : found.compactMap { $0 }
    }

    /// A name short enough to say after “click”, without what a recognizer cannot write: up to three words, 3 to 30
    /// characters. Nil for any other.
    static func usable(_ raw: String) -> String? {
        // "Save As…" is said without its dots.
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "….:")))
        let count = name.split(separator: " ").count
        guard (1...words).contains(count), (3...longest).contains(name.count), name.filter(\.isLetter).count >= 3,
              name.wholeMatch(of: /[\p{L}\p{N}][\p{L}\p{N} .&+'’-]*/) != nil
        else { return nil }
        return name
    }
}
