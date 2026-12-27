import AppKit
import VNCCore

/// Presses the player's own button on the watch page of the focused window, without the mouse.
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

    @MainActor private struct Player {
        let window, page, button: AXUIElement
        let url: URL
        let offered: Playback

        /// Check the live parent chain too: a page can move a control during a walk.
        func current(in app: AXUIElement) -> Playback? {
            let copy = NamedElements.copy
            guard let action = Node(button)?.offered else { return nil }
            var child = button
            var found = false
            for _ in 0..<64 {
                guard let parent = NamedElements.element(copy(child, kAXParentAttribute)),
                    let role = copy(parent, kAXRoleAttribute) as? String else { return nil }
                if role == "AXWebArea" {
                    guard !found, CFEqual(parent, page) else { return nil }
                    found = true
                }
                if CFEqual(parent, window) {
                    guard found, copy(page, kAXURLAttribute) as? URL == url,
                        let focused = NamedElements.element(copy(app, kAXFocusedWindowAttribute)), CFEqual(window, focused),
                        let box = ThisMac.frame(of: page), let frame = ThisMac.frame(of: window), box.intersects(frame)
                    else { return nil }
                    return action
                }
                child = parent
            }
            return nil
        }
    }

    /// The one page of the focused window. Only what is around it is walked, so this is quick on any page.
    private static func page(in window: AXUIElement) -> (AXUIElement, URL)? {
        let deadline = ContinuousClock.now + .milliseconds(250)
        var found: (AXUIElement, URL)?
        var stack = [window]
        var remaining = 1500
        while let element = stack.popLast() {
            guard remaining > 0, ContinuousClock.now < deadline, let node = Node(element),
                node.role != kAXSheetRole, node.role != "AXDialog" else { return nil }
            remaining -= 1
            guard node.role == "AXWebArea" else { stack += node.children; continue }
            guard found == nil, let url = NamedElements.copy(element, kAXURLAttribute) as? URL, Playback.watchPage(url)
            else { return nil }
            found = (element, url)
        }
        return found
    }

    /// The browser's own search, as VoiceOver uses it: a page with its comments has thousands of elements to walk.
    /// It looks into embedded documents too, so a second player anywhere is seen, and `current` tells whose it is.
    private static func find(in app: AXUIElement) -> Player? {
        guard let window = NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)),
            NamedElements.copy(window, kAXRoleAttribute) as? String == kAXWindowRole,
            let (page, url) = page(in: window) else { return nil }
        let limit = 20
        var player: Player?
        for text in Playback.searches {
            var value: CFTypeRef?
            let query: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXDirection": "AXDirectionNext",
                                        "AXSearchText": text, "AXResultsLimit": limit]
            guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString,
                                                             query as CFDictionary, &value) == .success,
                let buttons = value as? [AXUIElement], buttons.count < limit else { return nil }
            for button in buttons {
                guard let offered = Node(button)?.offered, player.map({ !CFEqual($0.button, button) }) ?? true else { continue }
                guard player == nil else { return nil }
                player = Player(window: window, page: page, button: button, url: url, offered: offered)
            }
        }
        return player
    }

    enum Outcome { case done, nothingPressed, unconfirmed }

    /// Only `nothingPressed` is safe to hand over. After AXPress even an error is uncertain delivery, never a miss.
    static func perform(_ action: Playback) async throws -> Outcome {
        let pid = ThisMac.expected
        guard Browsers.isKnown(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
            !ThisMac.checkOnly else { return .nothingPressed }
        let app = AXUIElementCreateApplication(pid)
        var actions: CFArray?
        guard let player = find(in: app), SystemDialogs.find(front: pid) == nil,
            ThisMac.menuWindows().isEmpty,
            AXUIElementCopyActionNames(player.button, &actions) == .success,
            (actions as? [String])?.contains(kAXPressAction) == true,
            player.current(in: app) == player.offered,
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
            if let now = player.current(in: app), now != action {
                print("YouTube is \(state)")
                return .done
            }
            try await ThisMac.pause(0.025)
        }
        return .unconfirmed
    }
}
