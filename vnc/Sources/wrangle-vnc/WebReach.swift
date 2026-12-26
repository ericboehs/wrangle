import ApplicationServices
import VNCCore

/// Only a miss in the ordinary screen search can get here. Keep the actual AX objects across the
/// scroll: a page can substitute another link with identical text in its scroll handler.
@MainActor
final class WebReach {
    struct Restart: Error { let picture: Framebuffer }
    static var scrolled: WebReach?
    private var before: (target: NamedTarget, control: AXUIElement, element: AXUIElement, window: AXUIElement, url: URL?)?
    private var places: [VNCSaysMatch] = []
    private var display = CGRect.zero
    private var scale = 1.0

    func consider(_ query: String, tree: NamedTree, elements: [AXUIElement]) -> Bool {
        let copy = NamedElements.copy
        guard let window = elements.first,
            let target = tree.beyond(query, loaded: { copy(elements[$0], "AXLoaded") as? Bool == true }, collapsed: {
                // WebKit returns false even where AXExpanded does not apply. Only trust advertised attributes.
                var list: CFArray?
                guard AXUIElementCopyAttributeNames(elements[$0], &list) == .success, let names = list as? [String] else { return true }
                return names.contains(kAXExpandedAttribute) && copy(elements[$0], kAXExpandedAttribute) as? Bool != true
            }) else { return false }
        let control = elements[target.control]
        before = (target, control, elements[target.index], window, copy(control, kAXURLAttribute) as? URL)
        return true
    }

    func scroll(_ query: String, in app: AXUIElement, last: Framebuffer?) async throws {
        guard let before, SystemDialogs.shown == nil, SystemDialogs.find(front: ThisMac.expected) == nil,
            ThisMac.menuWindows().isEmpty, let frame = ThisMac.frame(of: before.window),
            let windows = NamedElements.copy(app, kAXWindowsAttribute) as? [AXUIElement],
            clear(query, windows: windows, except: before.window, frame: frame), let last,
            try await stillMissing(query, last: last, window: before.window),
            let focused = NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)), CFEqual(focused, before.window),
            ThisMac.frame(of: before.control) == before.target.box else { return }
        try ThisMac.checkFront()
        guard AXUIElementPerformAction(before.control, "AXScrollToVisible" as CFString) == .success else { return }
        // Safari may animate across several screens. AX can already report the destination while
        // the first captured picture still shows a frame in transit.
        ThisMac.lap("scroll started")
        let deadline = ContinuousClock.now + .milliseconds(650)
        var previous: (CGRect?, Framebuffer)?
        while true {
            try await ThisMac.pause(0.05)
            let waited = ContinuousClock.now >= deadline
            let picture = try await ThisMac.capture()
            let current = (ThisMac.frame(of: before.control), picture)
            if !waited, previous.map({ before.target.settled(from: last, previous: $0, current: current) }) != true {
                previous = current
                continue
            }
            if current.0?.minY == before.target.box.minY { return }
            Self.scrolled = self
            throw Restart(picture: picture)
        }
    }

    /// No input yet. A clock or animation may have changed a pixel while the document was read.
    /// If so, require a fresh miss and the very same unique offscreen control, not just a similar picture.
    private func stillMissing(_ query: String, last: Framebuffer, window: AXUIElement) async throws -> Bool {
        let now = try await ThisMac.capture()
        if ClickEffect.alike(last, now) { return true }
        guard let before, VNCSays.places(query: query, in: try await WrangleVNC.recognizeText(now)).isEmpty else { return false }
        let display = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        let (tree, elements) = NamedElements.walk([window], display: display, query: query, document: true)
        let check = WebReach()
        return check.consider(query, tree: tree, elements: elements) && check.before.map {
            CFEqual($0.control, before.control) && CFEqual($0.element, before.element)
                && $0.target == before.target && $0.url == before.url
        } == true && ThisMac.menuWindows().isEmpty && SystemDialogs.find(front: ThisMac.expected) == nil
    }

    private func clear(_ query: String, windows: [AXUIElement], except window: AXUIElement, frame: CGRect) -> Bool {
        let others = windows.filter { !CFEqual($0, window) && NamedElements.copy($0, kAXMinimizedAttribute) as? Bool != true }
        let stack = ThisMac.windows().filter { $0[kCGWindowOwnerPID as String] as? pid_t == ThisMac.expected }.map(ThisMac.bounds)
        let showing = NamesFirst.uncovered(others.map { ThisMac.frame(of: $0) ?? .null }, by: frame, stack: stack).map { others[$0] }
        guard !showing.isEmpty else { return true }
        let all = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        let tree = NamedElements.walk(showing, display: all, query: query).tree
        return tree.complete && !tree.awaitsPage && !tree.nodes.contains { $0.shown != nil && NamedTree.names(query, $0) }
    }

    func remember(_ query: String, lines: [OCRLine], display: CGRect, scale: Double) {
        places = VNCSays.places(query: query, in: lines)
        self.display = display
        self.scale = scale
    }

    func matches(_ picked: NamedElements.Picked) -> Bool {
        guard let before, let target = picked.target, target.follows(before.target),
            CFEqual(before.control, picked.control), CFEqual(before.element, picked.element),
            before.url == NamedElements.copy(picked.control, kAXURLAttribute) as? URL else { return false }
        // A small underlined link may only read in the close picture. Never accept the icon exception
        // in place of drawn words here; aim still has to read them on the control itself.
        return target.accountsForScroll(places.map {
            CGPoint(x: display.minX + Double($0.centerX) / scale, y: display.minY + Double($0.centerY) / scale)
        })
    }
}
