import AppKit
import ScreenCaptureKit
import VNCCore

/// An accessibility element that can be compared.
private struct Same: Equatable {
    let element: AXUIElement?
    static func == (one: Same, other: Same) -> Bool {
        switch (one.element, other.element) {
        case (nil, nil): true
        case let (one?, other?): CFEqual(one, other)
        default: false
        }
    }
}

/// Pictures of one window, for the proof that a press did something. One pixel a point is enough to see a change.
/// Each is waited for: when a program ends while macOS takes a picture for it, macOS soon asks the user again whether it
/// may record the screen.
private actor WindowPictures {
    private let number: Int
    private var filter: SCContentFilter?

    init(of number: Int) { self.number = number }

    func take() async -> Framebuffer? {
        if filter == nil {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            filter = content?.windows.first { Int($0.windowID) == number }.map { SCContentFilter(desktopIndependentWindow: $0) }
        }
        guard let filter else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(filter.contentRect.width))
        configuration.height = max(1, Int(filter.contentRect.height))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        else { return nil }
        return try? ThisMac.frame(of: image)
    }
}

/// The app in front, as DirectPress asks about it. It posts no event and never touches the mouse.
@MainActor
private final class FrontApp: PressWorld {
    struct Scene: Equatable {
        let windows: Set<Int>
        let window: Same
    }
    struct State: Equatable {
        let scene: Scene
        let title: String?
        let focused: Same
        let there: Bool
        let says: [NamedNode]
        let value: String?
        let selected: Bool?
    }

    private static let budget: TimeInterval = 0.5
    private static let limit = 4000

    private let pid: pid_t
    private let app: AXUIElement
    private let window: AXUIElement?
    private let box: CGRect
    private let display: CGRect
    private let pictures: WindowPictures?
    private var before: Framebuffer?

    init(_ pid: pid_t) {
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
        let window = ThisMac.element(ThisMac.attribute(app, kAXFocusedWindowAttribute))
        self.window = window
        let box = window.flatMap(ThisMac.frame(of:)) ?? .null
        self.box = box
        display = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        let number = ThisMac.windows().first {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && WindowFrames.same(box, ThisMac.bounds(of: $0))
        }?[kCGWindowNumber as String] as? Int
        pictures = number.map(WindowPictures.init)
    }

    private func focusedWindow() -> AXUIElement? { ThisMac.element(ThisMac.attribute(app, kAXFocusedWindowAttribute)) }

    func scene() -> Scene {
        let windows = ThisMac.windows().filter { !PressRules.passes(owner: $0[kCGWindowOwnerName as String] as? String ?? "") }
        return Scene(windows: Set(windows.compactMap { $0[kCGWindowNumber as String] as? Int }), window: Same(element: focusedWindow()))
    }

    func blocked() -> PressDecline? {
        let running = NSRunningApplication(processIdentifier: pid)
        if SystemDialogs.find(front: pid) != nil || SystemDialogs.passwordPrompt(front: pid)
            || SystemDialog.prompts(owner: running?.localizedName ?? "", bundle: running?.bundleIdentifier ?? "") { return .dialog }
        if !ThisMac.menuWindows().isEmpty { return .menu }
        if drawsPages(running) { return .drawsPages }
        guard let window else { return .unreadable }
        // A modal window that is not the one in front, nor what a sheet in front hangs on.
        let modal = others().contains { ThisMac.attribute($0, kAXModalAttribute) as? Bool == true }
        return modal && ThisMac.attribute(window, kAXModalAttribute) as? Bool != true ? .dialog : nil
    }

    private func drawsPages(_ running: NSRunningApplication?) -> Bool {
        guard let url = running?.bundleURL, let bundle = Bundle(url: url) else { return false }
        let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let frameworks = bundle.privateFrameworksPath.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0) }
        return PressRules.drawsPages(schemes: types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] },
                                     frameworks: frameworks ?? [])
    }

    /// The app's other windows that show.
    private func others() -> [AXUIElement] {
        (ThisMac.attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { other in
            window.map { !CFEqual(other, $0) } ?? true && ThisMac.attribute(other, kAXMinimizedAttribute) as? Bool != true
        }
    }

    func read(_ query: String) throws -> (tree: NamedTree, elements: [AXUIElement]) {
        guard let window else { throw PressDecline.unreadable }
        let deadline = Date().addingTimeInterval(Self.budget)
        // On the screen like a button, though in no window.
        let bar = ThisMac.element(ThisMac.attribute(app, kAXMenuBarAttribute)).map(ThisMac.children) ?? []
        guard !bar.contains(where: { title in
            (ThisMac.attribute(title, kAXTitleAttribute) as? String).map { NamedTree.isWhole(query, $0) } ?? false
        }) else { throw PressDecline.several }
        return walk([window] + others(), query, until: deadline)
    }

    func read(again element: AXUIElement, _ query: String) -> (tree: NamedTree, elements: [AXUIElement]) {
        walk([element], query, until: Date().addingTimeInterval(Self.budget / 2))
    }

    private func walk(_ roots: [AXUIElement], _ query: String, until deadline: Date) -> (tree: NamedTree, elements: [AXUIElement]) {
        var seen: [CFHashCode: [AXUIElement]] = [:]
        return NamedTree.walk(roots, display: display, limit: Self.limit, expired: { Date() > deadline }, read: { element in
            // A sheet in front is also in its window, and a cell in its column.
            let hash = CFHash(element)
            guard seen[hash]?.contains(where: { CFEqual($0, element) }) != true else {
                return (NamedNode(role: "", hidden: true), [])
            }
            seen[hash, default: []].append(element)
            guard let (node, children) = NamedElements.read(element, query: query) else { return nil }
            return (node, node.role == kAXColumnRole ? [] : children)
        })
    }

    func same(_ one: AXUIElement, _ other: AXUIElement) -> Bool { CFEqual(one, other) }

    func hit(at point: CGPoint) -> [AXUIElement] {
        guard let hit = ThisMac.hitElement(at: point) else { return [] }
        return [hit] + (ThisMac.ancestors(of: hit) ?? [])
    }

    func takesPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success
            && (names as? [String])?.contains(kAXPressAction) == true
    }

    func selection(of table: AXUIElement) -> [AXUIElement]? {
        var may: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(table, kAXSelectedRowsAttribute as CFString, &may) == .success, may.boolValue
        else { return nil }
        return ThisMac.attribute(table, kAXSelectedRowsAttribute) as? [AXUIElement]
    }

    func pictured() async -> Bool {
        before = await pictures?.take()
        return before != nil
    }

    func shows(_ shown: CGRect) -> Bool {
        before.map { !ClickEffect.isBlank(shown.offsetBy(dx: -box.minX, dy: -box.minY), in: $0) } ?? false
    }

    func checkFront() throws { try ThisMac.checkFront() }
    func show(at point: CGPoint) { ThisMac.pointer.press(at: point) }

    func press(_ element: AXUIElement) -> PressAnswer {
        PressAnswer(AXUIElementPerformAction(element, kAXPressAction as CFString))
    }

    func select(_ row: AXUIElement, in table: AXUIElement) -> PressAnswer {
        PressAnswer(AXUIElementSetAttributeValue(table, kAXSelectedRowsAttribute as CFString, [row] as CFArray))
    }

    func state(of element: AXUIElement, _ query: String) -> State {
        let read = NamedElements.read(element, query: query)
        // A checkbox's value is a number. Never a field's: those are not pressed.
        let value = ThisMac.attribute(element, kAXValueAttribute).map { String(describing: $0) }
        return State(scene: scene(), title: window.flatMap { ThisMac.attribute($0, kAXTitleAttribute) as? String },
                     focused: Same(element: ThisMac.element(ThisMac.attribute(app, kAXFocusedUIElementAttribute))),
                     there: read != nil, says: read.map { [$0.node] } ?? [], value: value,
                     selected: ThisMac.attribute(element, kAXSelectedAttribute) as? Bool)
    }

    func pictureChanged(at point: CGPoint) async -> Bool {
        guard let before, let now = await pictures?.take() else { return false }
        return ClickEffect.changed(before: before, after: now, x: Int(point.x - box.minX), y: Int(point.y - box.minY))
    }

    func pause(_ seconds: Double) async throws { try await ThisMac.pause(seconds) }
    var clock: Double { ProcessInfo.processInfo.systemUptime }
}

extension ThisMac {
    private static let pressing = ProcessInfo.processInfo.environment["WRANGLE_DIRECT_PRESS"] != "0"
    private static let tracing = ProcessInfo.processInfo.environment["WRANGLE_CLICK_TRACE"] == "1"

    /// The steps up to the next opening. A click by name that starts them may be a press by accessibility; else, and
    /// for all else, the mouse way. `more`: other parts of the request follow. `after`: a direct press came right before, so
    /// what this one names may still be on its way.
    static func carryOut(_ steps: [VNCBatchStep], first: Int, more: Bool, after: Bool = false) async throws -> Bool {
        guard let step = steps.first, case .click(.says(let query), _, _) = step.action else {
            return try await run(steps, first: first)
        }
        var trace = PressTrace()
        var outcome = PressOutcome.mouse(.off)
        if let why = PressRules.declines(steps, on: pressing, agent: strict, answered: checkOnly || !allowedAsks.isEmpty) {
            outcome = .mouse(why)
        } else {
            // An app that does not answer must not hold up the mouse way.
            limitAccessibility(to: 0.25)
            defer { limitAccessibility(to: nil) }
            do {
                let rows = PressRules.maySelect(before: steps.dropFirst(), more: more)
                let deadline = Date().addingTimeInterval(after ? PressRules.patience : 0)
                while true {
                    trace = PressTrace()
                    outcome = try await DirectPress.run(query, rows: rows, in: FrontApp(expected), lap: { trace.add($0, $1) })
                    let wait: Bool = switch outcome {
                    case .mouse(let why): why.passes
                    case .turnedOff: true
                    case .pressed: false
                    }
                    guard wait, Date() < deadline else { break }
                    try await pause(0.05)
                }
            } catch let moved as Moved {
                stopped(at: first, by: moved)
                return false
            }
        }
        let line = { (reason: String?) in
            VNCBatchReport.stepLine(number: first, step: step, state: nil, stopped: reason != nil, reason: reason)
        }
        switch outcome {
        case .mouse(let why):
            let began = Date()
            defer {
                trace.add("mouse", Int(Date().timeIntervalSince(began) * 1000))
                if tracing { print(trace.line(mouse: why)) }
            }
            return try await run(steps, first: first)
        case .turnedOff:
            print(line("STOPPED: what has that name is turned off"))
            return false
        case .pressed(let remark):
            if tracing { print(trace.line(mouse: nil)) }
            print(line(nil) + (remark.map { ", \($0)" } ?? ""))
            opening = false
            let rest = Array(steps.dropFirst())
            guard more || !rest.isEmpty else { return true }
            guard remark == nil else {
                print("step \(first + 1) STOPPED: the click before it may not have worked")
                return false
            }
            guard let next = rest.first else { return true }
            // Its effect was waited for already; a key needs the app to have moved its focus too.
            let clicks = if case .click = next.action { true } else { false }
            try await pause(step.wait ?? (clicks ? 0.1 : 0.2))
            return try await carryOut(rest, first: first + 1, more: more, after: true)
        }
    }
}
