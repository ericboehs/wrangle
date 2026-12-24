import CoreGraphics
import Foundation

/// Which windows of other processes count as a dialog on top of the screen, and what a click in one needs. Kept
/// apart from the window list and Accessibility so it can be tested.
public struct ScreenWindow: Equatable, Sendable {
    public var number: Int
    public var pid: pid_t
    public var owner: String
    public var bundle: String
    public var layer: Int
    public var bounds: CGRect
    public var alpha: Double
    /// Part of macOS, by where its program is.
    public var system: Bool
    /// An app with a Dock icon and a menu bar.
    public var regular: Bool

    public init(number: Int, pid: pid_t, owner: String, bundle: String = "", layer: Int = 0, bounds: CGRect,
                alpha: Double = 1, system: Bool = false, regular: Bool = false) {
        self.number = number
        self.pid = pid
        self.owner = owner
        self.bundle = bundle
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
        self.system = system
        self.regular = regular
    }

    /// A part of macOS that is no app of its own: it only ever shows itself to ask or tell something.
    public var helper: Bool { system && !regular }
}

/// What accessibility says of one window.
public struct DialogFacts: Equatable, Sendable {
    public var subrole: String?
    public var modal: Bool
    public var buttons: [String]
    public var texts: [String]
    public var password: Bool
    /// Everything in the window was read.
    public var complete: Bool

    public init(subrole: String? = nil, modal: Bool = false, buttons: [String] = [], texts: [String] = [],
                password: Bool = false, complete: Bool = true) {
        self.subrole = subrole
        self.modal = modal
        self.buttons = buttons
        self.texts = texts
        self.password = password
        self.complete = complete
    }
}

public enum SystemDialog {
    public enum Kind: Equatable, Sendable {
        /// Asks for a password or Touch ID: nobody but the user presses anything there.
        case password
        /// Grants a privacy permission, or opens what was downloaded: the agent never presses anything there.
        case permission
        case alert
    }

    static let passwordOwners: Set<String> = [
        "securityagent", "com.apple.securityagent", "coreautha", "coreauthd", "com.apple.localauthentication.uiagent",
        "localauthenticationremoteservice", "com.apple.localauthenticationremoteservice", "authorizationhost",
        "com.apple.authorizationhost",
    ]
    static let permissionOwners: Set<String> = [
        "usernotificationcenter", "com.apple.usernotificationcenter", "universalaccessauthwarn",
        "com.apple.accessibility.universalaccessauthwarn", "coreservicesuiagent", "com.apple.coreservices.uiagent",
        "tccd", "com.apple.tccd",
    ]
    /// Parts of macOS that are always there or pass by, and the panels an app opens files with. Never a dialog.
    static let furniture: Set<String> = [
        "window server", "dock", "com.apple.dock", "notification center", "com.apple.notificationcenterui",
        "control center", "control centre", "com.apple.controlcenter", "systemuiserver", "com.apple.systemuiserver",
        "spotlight", "com.apple.spotlight", "windowmanager", "com.apple.windowmanager", "textinputmenuagent",
        "com.apple.textinputmenuagent", "textinputswitcher", "com.apple.textinputswitcher", "wallpaper",
        "com.apple.wallpaper.agent", "screencaptureui", "com.apple.screencaptureui", "osduihelper",
        "com.apple.osduihelper", "siri", "com.apple.siri", "com.apple.appkit.xpc.openandsavepanelservice",
        "com.apple.quicklook.quicklookuiservice", "com.apple.universalcontrol",
    ]
    /// Menu bar, its extras, menus, tooltips and what is dragged.
    static let passingLayers = 19...103

    private static func named(_ window: ScreenWindow, in list: Set<String>) -> Bool {
        list.contains(window.owner.lowercased()) || list.contains(window.bundle.lowercased())
    }

    static func ours(_ window: ScreenWindow) -> Bool {
        window.bundle.lowercased().hasPrefix("com.ericboehs.wrangle") || window.owner.lowercased().hasPrefix("wrangle")
            || AgentPointer.isOverlay(owner: window.owner, layer: window.layer)
    }

    /// A window of what asks for passwords, wherever it is: a dialog or not, covered or not.
    public static func asksPassword(_ window: ScreenWindow) -> Bool {
        named(window, in: passwordOwners) && window.alpha > 0.05 && window.bounds.width >= 150 && window.bounds.height >= 70
    }

    /// The program shows password, permission or security prompts, so nothing of it is ever clicked as a plain window.
    public static func prompts(owner: String, bundle: String) -> Bool {
        known(ScreenWindow(number: 0, pid: 0, owner: owner, bundle: bundle, bounds: .zero))
    }

    static func known(_ window: ScreenWindow) -> Bool {
        named(window, in: passwordOwners) || named(window, in: permissionOwners)
    }

    /// The dialog on top, from the windows front to back. Not Wrangle's own, not the furniture of macOS, and of the
    /// app in front only when that is itself a part of macOS that asks something. Nothing may cover it, and
    /// - a part of macOS that is no app of its own: a dialog or modal window, or a small one with a named button
    ///   (those known to ask for passwords and permissions count even when unreadable);
    /// - any other app: a dialog that is modal, above the window of the app in front.
    /// `facts` is asked only about windows that pass everything else.
    public static func find(_ windows: [ScreenWindow], front: pid_t, facts: (ScreenWindow) -> DialogFacts?) -> ScreenWindow? {
        var above: [CGRect] = []
        var behindFront = false
        for window in windows {
            guard window.alpha > 0.05, !named(window, in: furniture), !ours(window) else { continue }
            guard known(window) || !passingLayers.contains(window.layer) else { continue }
            defer {
                // An overlay far above everything (a drawing, a dimmer) is often see-through; whether it takes the click
                // is asked of the screen itself before one is sent.
                if window.layer < passingLayers.lowerBound { above.append(window.bounds) }
                if window.pid == front, window.layer == 0 { behindFront = true }
            }
            guard window.pid != front || window.helper || known(window), window.layer >= 0,
                window.bounds.width >= 150, window.bounds.height >= 70,
                !above.contains(where: { $0.intersects(window.bounds.insetBy(dx: 4, dy: 4)) }),
                window.helper || known(window) || !behindFront
            else { continue }
            let read = facts(window)
            if known(window) { return window }
            guard let read else { continue }
            let dialog = ["AXDialog", "AXSystemDialog"].contains(read.subrole ?? "")
            let small = window.bounds.width <= 900 && window.bounds.height <= 700
            let asks = window.helper
                ? dialog || read.modal || (small && !read.buttons.isEmpty)
                : read.modal && !read.buttons.isEmpty
            if asks { return window }
        }
        return nil
    }

    private static let passwordText = try! NSRegularExpression(
        pattern: #"(?i)\b(?:password|passcode|touch\s+id|face\s+id)\b"#)
    private static let permissionText = try! NSRegularExpression(
        pattern: #"(?i)\bwould\s+like\s+(?:to|access)\b|\bwants?\s+(?:to|access)\b|\ballow\b|\bprivacy\b|\bdownloaded\b|\bmalware\b|\bmalicious\b|\bunidentified\s+developer\b|\badministrator\b|\btrying\s+to\b|\bsure\s+you\s+want\s+to\s+open\b"#)

    private static func says(_ pattern: NSRegularExpression, _ texts: [String]) -> Bool {
        texts.contains { pattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    public static func kind(_ window: ScreenWindow, _ facts: DialogFacts?) -> Kind {
        if named(window, in: passwordOwners) || facts?.password == true { return .password }
        let said = (facts?.texts ?? []) + (facts?.buttons ?? [])
        if window.helper, says(passwordText, said) { return .password }
        return named(window, in: permissionOwners) || says(permissionText, said) ? .permission : .alert
    }

    /// Labels that change nothing. Everything else in a system dialog waits for the user's yes.
    static let harmless: Set<String> = ["cancel", "not now", "later", "remind me later", "maybe later", "dismiss",
                                        "don't allow", "deny", "don't open", "ask me later"]

    public static func isHarmless(_ label: [String]) -> Bool {
        let said = FocusGuard.nonBlank(label).map { normal($0) }
        return !said.isEmpty && said.allSatisfy(harmless.contains)
    }

    private static func normal(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".…!").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func hasButton(_ query: String, _ facts: DialogFacts?) -> Bool {
        let wanted = normal(query)
        return !wanted.isEmpty && facts?.buttons.contains { normal($0) == wanted } == true
    }

    /// The apps the agent may not touch, and of those the ones it may not even see, as its guard lists them.
    public struct Owners: Decodable, Equatable, Sendable {
        public var blocked: [String]
        public var families: [String]
        public var hidden: [String]

        public func blocks(_ window: ScreenWindow) -> Bool {
            listed(window, blocked) || families.contains { window.bundle.lowercased().hasPrefix($0) }
        }
        public func hides(_ window: ScreenWindow) -> Bool { listed(window, hidden) }

        private func listed(_ window: ScreenWindow, _ list: [String]) -> Bool {
            let names = [window.owner, window.bundle].map(squeezed).filter { !$0.isEmpty }
            return list.contains { names.contains(squeezed($0)) }
        }
        private func squeezed(_ name: String) -> String {
            let name = name.lowercased()
            return (name.hasSuffix(".app") ? String(name.dropLast(4)) : name).filter { !$0.isWhitespace && $0 != "-" }
        }
    }

    /// Whether a reason is `answer`'s question about a button. A yes to one is for that dialog and nowhere else.
    public static func isAsk(_ reason: String) -> Bool {
        reason.hasPrefix("it presses ") && reason.contains(" in the system dialog from ")
    }

    public enum Answer: Equatable, Sendable {
        case press
        case ask(String)
        case refuse(String)
    }

    /// `agent`: a model chose the click, not the user's own words. `owners` nil then refuses everything.
    public static func answer(_ window: ScreenWindow, _ facts: DialogFacts?, label: [String], agent: Bool,
                              owners: Owners?) -> Answer {
        let from = "from \(FocusGuard.quote(window.owner))"
        switch kind(window, facts) {
        case .password: return .refuse("that's a system password prompt (\(from)); click it yourself")
        case .permission where agent:
            return .refuse("that's a system permission or security prompt (\(from)); the agent never answers those, click it yourself")
        default: break
        }
        if agent {
            guard let owners, !owners.blocks(window) else {
                return .refuse("that dialog is \(from), which the agent may not touch; click it yourself")
            }
            guard let facts, facts.complete, !FocusGuard.nonBlank(facts.texts).isEmpty else {
                return .refuse("the system dialog \(from) cannot be read, so it may be a security prompt; click it yourself")
            }
        }
        if isHarmless(label) { return .press }
        // Bound to the label and the whole message; a countdown in it does not make it another dialog.
        let all = [window.owner, "\(window.number)"] + label + (facts?.texts ?? []).map { $0.filter { !$0.isNumber } }
        let button = FocusGuard.nonBlank(label).first.map { "\"\(FocusGuard.quote($0))\"" } ?? "a button that cannot be read"
        return .ask("it presses \(button) in the system dialog \(from) (#\(FocusGuard.tag(all)))")
    }
}
