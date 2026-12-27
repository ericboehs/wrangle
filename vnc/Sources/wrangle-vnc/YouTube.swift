import AppKit
import VNCCore

/// Presses the player's own button on a watch page, without the mouse: in the window the user works in, or else in
/// another window of a browser, which stays where it is.
@MainActor
enum YouTube {
    private static let attributes = [kAXRoleAttribute, kAXChildrenAttribute, kAXTitleAttribute,
                                     kAXDescriptionAttribute, kAXEnabledAttribute]

    @MainActor private struct Node {
        let role: String
        let children: [AXUIElement]
        let offered: Playback?

        init?(_ element: AXUIElement) {
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &result) == .success,
                let values = result as? [AnyObject], values.count == attributes.count,
                let role = values[0] as? String, !role.isEmpty else { return nil }
            self.role = role
            if let list = values[1] as? [AXUIElement] {
                children = list
            } else {
                // Unsupported on leaves. A timeout or a vanished subtree cannot establish uniqueness.
                var error = AXError.success
                guard CFGetTypeID(values[1]) == AXValueGetTypeID(),
                    AXValueGetValue(values[1] as! AXValue, .axError, &error),
                    error == .attributeUnsupported || error == .noValue else { return nil }
                children = []
            }
            offered = role == kAXButtonRole && values[4] as? Bool == true
                ? Playback.offered(title: values[2] as? String, description: values[3] as? String) : nil
        }
    }

    @MainActor struct Player {
        let app, window, page, button: AXUIElement
        let url: URL
        let offered: Playback
        var focused = false

        /// Check the live parent chain too: a page can move a control during a walk.
        func current() -> Playback? {
            (focused && !isFront) || !belongs(button, inMovie: true) ? nil : Node(button)?.offered
        }

        var isFront: Bool {
            guard let front = NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)) else { return false }
            return CFEqual(front, window)
        }

        func unique(_ text: String, key: String) -> AXUIElement? {
            let query: [String: Any] = ["AXSearchKey": key, "AXDirection": "AXDirectionNext",
                                        "AXSearchText": text, "AXResultsLimit": 2]
            var result: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString,
                                                             query as CFDictionary, &result) == .success,
                let matches = result as? [AXUIElement], matches.count == 1 else { return nil }
            return matches[0]
        }

        func isMovie(_ root: AXUIElement) -> Bool {
            guard NamedElements.copy(root, "AXDOMIdentifier") as? String == "movie_player",
                let classes = NamedElements.copy(root, "AXDOMClassList") as? [String] else { return false }
            return classes.contains("html5-video-player") && !classes.contains("ad-showing") && !classes.contains("ad-interrupting")
        }

        func belongs(_ control: AXUIElement, inMovie: Bool = false) -> Bool {
            let copy = NamedElements.copy
            var child = control
            var found = false, movie = !inMovie
            for _ in 0..<64 {
                guard let parent = NamedElements.element(copy(child, kAXParentAttribute)),
                    let role = copy(parent, kAXRoleAttribute) as? String else { return false }
                if !movie { movie = isMovie(parent) }
                if role == "AXWebArea" {
                    guard movie, !found, CFEqual(parent, page) else { return false }
                    found = true
                }
                if CFEqual(parent, window) {
                    guard found, copy(page, kAXURLAttribute) as? URL == url,
                        (copy(app, kAXWindowsAttribute) as? [AXUIElement])?.contains(where: { CFEqual(window, $0) }) == true,
                        let box = ThisMac.frame(of: page), let frame = ThisMac.frame(of: window), box.intersects(frame)
                    else { return false }
                    return true
                }
                child = parent
            }
            return false
        }
    }

    /// A window that did not answer in time, or shows a sheet or two players: who knows what plays in it.
    private struct Unread: Error {}

    /// The watch page a window shows, nil when it shows none. Only what is around it is walked, so this is quick on any page.
    private static func page(in window: AXUIElement, until deadline: ContinuousClock.Instant, focused: Bool) throws -> (AXUIElement, URL)? {
        var found: (AXUIElement, URL)?
        var stack = [window]
        var remaining = 1500
        while let element = stack.popLast() {
            guard remaining > 0, ContinuousClock.now < deadline, let node = Node(element),
                node.role != kAXSheetRole, node.role != "AXDialog" else {
                if focused && found == nil { return nil }
                throw Unread()
            }
            remaining -= 1
            guard node.role == "AXWebArea" else { stack += node.children; continue }
            var value: CFTypeRef?
            let read = AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value)
            guard read == .success, let url = value as? URL else {
                if focused && found == nil { return nil }
                throw Unread()
            }
            guard Playback.watchPage(url) else { continue }
            guard found == nil else { throw Unread() }
            found = (element, url)
        }
        return found
    }

    /// The browser's own search, as VoiceOver uses it: a page with its comments has thousands of elements to walk.
    /// It looks into embedded documents too, so a second player anywhere is seen, and `current` tells whose it is.
    private static func find(in window: AXUIElement, of app: AXUIElement, until deadline: ContinuousClock.Instant,
                             focused: Bool = false) throws -> Player? {
        guard let role = NamedElements.copy(window, kAXRoleAttribute) as? String else {
            if focused { return nil }
            throw Unread()
        }
        guard role == kAXWindowRole, let (page, url) = try page(in: window, until: deadline, focused: focused) else { return nil }
        let limit = 20
        var player: Player?
        for text in Playback.searches {
            var value: CFTypeRef?
            let query: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXDirection": "AXDirectionNext",
                                        "AXSearchText": text, "AXResultsLimit": limit]
            guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString,
                                                             query as CFDictionary, &value) == .success,
                let buttons = value as? [AXUIElement], buttons.count < limit else { throw Unread() }
            for button in buttons {
                guard let offered = Node(button)?.offered, player.map({ !CFEqual($0.button, button) }) ?? true else { continue }
                guard player == nil else { throw Unread() }
                player = Player(app: app, window: window, page: page, button: button, url: url, offered: offered)
            }
        }
        guard player != nil else { throw Unread() }
        player?.focused = focused
        return player
    }

    static func focused(until deadline: ContinuousClock.Instant) throws -> Player? {
        let pid = ThisMac.expected
        guard Browsers.isKnown(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let window = NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)) else { return nil }
        return try find(in: window, of: app, until: deadline, focused: true)
    }

    /// The players in all windows of the browsers that run. A tab that is not shown has none.
    static func players(until deadline: ContinuousClock.Instant) -> [Player]? {
        do {
            if let here = try focused(until: deadline) { return [here] }
        } catch { return nil }
        return everywhere(until: deadline)
    }

    private static func everywhere(until deadline: ContinuousClock.Instant) -> [Player]? {
        var players: [Player] = []
        for browser in NSWorkspace.shared.runningApplications where Browsers.isKnown(browser.bundleIdentifier) {
            let app = AXUIElementCreateApplication(browser.processIdentifier)
            guard let windows = NamedElements.copy(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            for window in windows {
                guard ContinuousClock.now < deadline else { return nil }
                do {
                    if let player = try find(in: window, of: app, until: deadline) { players.append(player) }
                } catch { return nil }
            }
        }
        return ContinuousClock.now < deadline ? players : nil
    }

    /// Unlike pause, a seek must never pick the first of several paused videos.
    static func singlePlayer(named: Bool) -> Player? {
        ThisMac.limitAccessibility()
        guard !ThisMac.checkOnly, SystemDialogs.find(front: ThisMac.expected) == nil, ThisMac.menuWindows().isEmpty else { return nil }
        let deadline = ContinuousClock.now + .seconds(1)
        if !named {
            guard let here = try? focused(until: deadline), here.current() == here.offered else { return nil }
            return here
        }
        guard let found = players(until: deadline), let index = Seek.choose(found.map(\.offered)) else { return nil }
        let player = found[index]
        return player.current() == player.offered ? player : nil
    }
}
