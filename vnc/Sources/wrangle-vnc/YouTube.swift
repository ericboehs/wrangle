import AppKit
import VNCCore

/// A complete search from the focused window. Never descend from one document into another.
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

    private static func find(in app: AXUIElement) -> Player? {
        let copy = NamedElements.copy
        guard let window = NamedElements.element(copy(app, kAXFocusedWindowAttribute)),
            copy(window, kAXRoleAttribute) as? String == kAXWindowRole else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(350)
        var document: (AXUIElement, URL)?
        var player: Player?
        var stack = [(window, false)]
        var remaining = 4000
        while let (element, onPage) = stack.popLast() {
            guard remaining > 0, ContinuousClock.now < deadline, let node = Node(element),
                node.role != kAXSheetRole, node.role != "AXDialog" else { return nil }
            remaining -= 1
            let web = node.role == "AXWebArea"
            if web {
                if onPage { continue }
                guard document == nil, let url = copy(element, kAXURLAttribute) as? URL, Playback.watchPage(url),
                    copy(element, "AXLoaded") as? Bool == true else { return nil }
                document = (element, url)
            }
            if onPage, let offered = node.offered, let (page, url) = document {
                guard player == nil else { return nil }
                player = Player(window: window, page: page, button: element, url: url, offered: offered)
            }
            guard node.children.count <= remaining else { return nil }
            stack += node.children.map { ($0, onPage || web) }
        }
        return player
    }

    /// False is safe to hand over. After AXPress even an error is uncertain delivery, never a miss.
    static func perform(_ action: Playback) async throws -> Bool {
        let pid = ThisMac.expected
        guard Browsers.isKnown(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
            !ThisMac.checkOnly else { return false }
        let app = AXUIElementCreateApplication(pid)
        var actions: CFArray?
        guard let player = find(in: app), SystemDialogs.find(front: pid) == nil,
            ThisMac.menuWindows().isEmpty,
            AXUIElementCopyActionNames(player.button, &actions) == .success,
            (actions as? [String])?.contains(kAXPressAction) == true,
            player.current(in: app) == player.offered,
            !ThisMac.strict || !ThisMac.refuses([kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                NamedElements.copy(player.button, $0) as? String
            }) else { return false }
        try ThisMac.checkFront()
        let state = action == .play ? "playing" : "paused"
        guard player.offered == action else {
            print("YouTube is already \(state)")
            return true
        }
        let deadline = ContinuousClock.now + .seconds(1)
        _ = AXUIElementPerformAction(player.button, kAXPressAction as CFString)
        while ContinuousClock.now < deadline {
            if let now = player.current(in: app), now != action {
                try ThisMac.checkFront()
                print("YouTube is \(state)")
                return true
            }
            try await ThisMac.pause(0.025)
        }
        throw VNCTransportError("YouTube \(action.rawValue) was attempted but the button change was not confirmed. Do not retry.")
    }
}
