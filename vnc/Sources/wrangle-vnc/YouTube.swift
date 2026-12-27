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

        /// Check the live parent chain too: a page can move a control during a walk.
        func current() -> Playback? {
            belongs(button) ? Node(button)?.offered : nil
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
    private static func page(in window: AXUIElement) throws -> (AXUIElement, URL)? {
        let deadline = ContinuousClock.now + .milliseconds(250)
        var found: (AXUIElement, URL)?
        var stack = [window]
        var remaining = 1500
        while let element = stack.popLast() {
            guard remaining > 0, ContinuousClock.now < deadline, let node = Node(element),
                node.role != kAXSheetRole, node.role != "AXDialog" else { throw Unread() }
            remaining -= 1
            guard node.role == "AXWebArea" else { stack += node.children; continue }
            guard let url = NamedElements.copy(element, kAXURLAttribute) as? URL, Playback.watchPage(url) else { continue }
            guard found == nil else { throw Unread() }
            found = (element, url)
        }
        return found
    }

    /// The browser's own search, as VoiceOver uses it: a page with its comments has thousands of elements to walk.
    /// It looks into embedded documents too, so a second player anywhere is seen, and `current` tells whose it is.
    private static func find(in window: AXUIElement, of app: AXUIElement, requirePlayer: Bool = false) throws -> Player? {
        guard NamedElements.copy(window, kAXRoleAttribute) as? String == kAXWindowRole,
            let (page, url) = try page(in: window) else { return nil }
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
        if requirePlayer && player == nil { throw Unread() }
        return player
    }

    /// The players in all windows of the browsers that run. A tab that is not shown has none.
    /// `all`: every window was read, so nothing plays that is not among them.
    private static func everywhere(requirePlayer: Bool = false) -> (players: [Player], all: Bool) {
        let deadline = ContinuousClock.now + .seconds(1)
        var players: [Player] = []
        var all = true
        for browser in NSWorkspace.shared.runningApplications where Browsers.isKnown(browser.bundleIdentifier) {
            let app = AXUIElementCreateApplication(browser.processIdentifier)
            guard ContinuousClock.now < deadline else { return (players, false) }
            guard let windows = NamedElements.copy(app, kAXWindowsAttribute) as? [AXUIElement] else { all = false; continue }
            for window in windows {
                guard ContinuousClock.now < deadline else { return (players, false) }
                do {
                    if let player = try find(in: window, of: app, requirePlayer: requirePlayer) { players.append(player) }
                } catch { all = false }
            }
        }
        return (players, all)
    }

    /// Unlike pause, a seek must never pick the first of several paused videos.
    static func singlePlayer() -> Player? {
        ThisMac.limitAccessibility()
        guard !ThisMac.checkOnly, SystemDialogs.find(front: ThisMac.expected) == nil, ThisMac.menuWindows().isEmpty else { return nil }
        let found = everywhere(requirePlayer: true)
        guard found.all, let index = Seek.choose(found.players.map(\.offered)) else { return nil }
        let player = found.players[index]
        return player.current() == player.offered ? player : nil
    }

    enum Outcome { case done, nothingPressed, unconfirmed }

    /// Only `nothingPressed` is safe to hand over. After AXPress even an error is uncertain delivery, never a miss.
    static func perform(_ action: Playback) async throws -> Outcome {
        let pid = ThisMac.expected
        ThisMac.limitAccessibility()
        guard !ThisMac.checkOnly, SystemDialogs.find(front: pid) == nil, ThisMac.menuWindows().isEmpty else { return .nothingPressed }
        let app = AXUIElementCreateApplication(pid)
        let here = Browsers.isKnown(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
            ? NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)).flatMap { try? find(in: $0, of: app) } : nil
        var players = here.map { [$0] } ?? []
        var chosen = Playback.choose(action, among: players.map(\.offered))
        // Not in the window in front, or paused there already: another one may be the one that is heard.
        if here == nil || (action == .pause && here?.offered == .play) {
            let found = everywhere()
            players = found.players
            chosen = Playback.choose(action, among: players.map(\.offered), all: found.all)
        }
        guard let chosen else { return .nothingPressed }
        let player = players[chosen]
        var actions: CFArray?
        guard AXUIElementCopyActionNames(player.button, &actions) == .success,
            (actions as? [String])?.contains(kAXPressAction) == true,
            player.current() == player.offered,
            !ThisMac.strict || !ThisMac.refuses([kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                NamedElements.copy(player.button, $0) as? String
            }) else { return .nothingPressed }
        try ThisMac.checkFront()
        let state = action == .play ? "playing" : "paused"
        guard player.offered == action else {
            print("YouTube is already \(state)")
            return .done
        }
        let deadline = ContinuousClock.now + .seconds(1)
        _ = AXUIElementPerformAction(player.button, kAXPressAction as CFString)
        while ContinuousClock.now < deadline {
            if let now = player.current(), now != action {
                print("YouTube is \(state)")
                return .done
            }
            try await ThisMac.pause(0.025)
        }
        return .unconfirmed
    }
}
