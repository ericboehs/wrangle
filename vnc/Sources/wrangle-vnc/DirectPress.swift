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

/// Every picture is waited for: when a program ends while macOS takes one for it, macOS soon asks the user again whether
/// it may record the screen.
enum ScreenPicture {
    private static let underWay = DispatchGroup()
    @MainActor private static var warmup = PictureWarmup()

    /// Start ScreenCaptureKit beside the accessibility walk. An empty inclusion list excludes
    /// even the desktop and Dock. In the VM even this empty request, which fails with -3811
    /// (internal error), pays the startup cost. Never fall back to a picture with content, or reuse this list.
    @MainActor static func warm() {
        warmup.start(in: underWay) {
            guard let display = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                .displays.first else { return }
            let filter = SCContentFilter(display: display, including: [], exceptingWindows: [])
            if #available(macOS 14.2, *) { filter.includeMenuBar = false }
            let configuration = SCStreamConfiguration()
            configuration.width = 32
            configuration.height = 32
            configuration.showsCursor = false
            _ = try? await take(filter, configuration)
        }
    }

    static func take(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration,
                     isolation: isolated (any Actor)? = #isolation) async throws -> CGImage {
        underWay.enter()
        return try await withCheckedThrowingContinuation { continuation in
            // Counted off here and not after the await, which would need the main actor that `finish` holds up.
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                underWay.leave()
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? VNCTransportError("cannot read the screen"))
                }
            }
        }
    }

    /// For a program that ends, once it holds nothing down. Not for long: macOS may hang, and one told to stop may be killed.
    static func finish(within seconds: Double) { _ = underWay.wait(timeout: .now() + seconds) }
}

/// Pictures of one window, for the proof that a press did something. One pixel a point is enough to see a change.
private actor WindowPictures {
    /// The window as ScreenCaptureKit knows it, looked up while the app is read. That takes no picture.
    private let filter: Task<Window?, Never>
    /// Made once and only read after.
    private struct Window: @unchecked Sendable { let filter: SCContentFilter }

    init(of number: Int) {
        filter = Task.detached {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return content?.windows.first { Int($0.windowID) == number }
                .map { Window(filter: SCContentFilter(desktopIndependentWindow: $0)) }
        }
    }

    func take() async -> Framebuffer? {
        guard let filter = await filter.value?.filter else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(filter.contentRect.width))
        configuration.height = max(1, Int(filter.contentRect.height))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await ScreenPicture.take(filter, configuration) else { return nil }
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
    private let keeps: Bool
    /// The whole screen before the press, for the mouse if it does the next step.
    private(set) var screen: Framebuffer?
    /// Set for a press with rules of its own. `judge`: why not to press what the first reading of the windows found, or
    /// nil. `prepare`: once that is there and uncovered, all checks that take time; what it throws ends the press.
    /// `sure`: right before the press.
    var judge: ((NamedTree) -> PressDecline?)?
    var toolbar: AXUIElement?
    var chrome = false
    var cellValues = false
    var followsRows: Bool { judge == nil && prepare == nil && toolbar == nil && !chrome }
    private var chromeTarget: AXUIElement?
    private let cursor = MacCursor.place
    var prepare: (() async throws -> Void)?
    var sure: (() throws -> Void)?
    private(set) var refusal: (any Error)?
    /// What `look` saw last.
    private var last: (window: Same, box: CGRect, pictures: WindowPictures?, picture: Framebuffer?)?

    /// `keeps`: steps follow, so `screen` is needed.
    init(_ pid: pid_t, keeps: Bool) {
        self.pid = pid
        self.keeps = keeps
        app = AXUIElementCreateApplication(pid)
        let window = ThisMac.element(ThisMac.attribute(app, kAXFocusedWindowAttribute))
        self.window = window
        let box = window.flatMap(ThisMac.frame(of:)) ?? .null
        self.box = box
        display = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        pictures = Self.pictures(of: pid, at: box)
    }

    private static func pictures(of pid: pid_t, at box: CGRect) -> WindowPictures? {
        let number = ThisMac.windows().first {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && WindowFrames.same(box, ThisMac.bounds(of: $0))
        }?[kCGWindowNumber as String] as? Int
        return number.map(WindowPictures.init)
    }

    private func focusedWindow() -> AXUIElement? { ThisMac.element(ThisMac.attribute(app, kAXFocusedWindowAttribute)) }

    func scene() -> Scene {
        let windows = ThisMac.windows().filter {
            !PressRules.passes(owner: $0[kCGWindowOwnerName as String] as? String ?? "",
                               ofFrontApp: $0[kCGWindowOwnerPID as String] as? pid_t == pid)
        }
        return Scene(windows: Set(windows.compactMap { $0[kCGWindowNumber as String] as? Int }), window: Same(element: focusedWindow()))
    }

    func blocked() -> PressDecline? {
        let running = NSRunningApplication(processIdentifier: pid)
        if SystemDialogs.find(front: pid) != nil || SystemDialogs.passwordPrompt(front: pid)
            || SystemDialog.prompts(owner: running?.localizedName ?? "", bundle: running?.bundleIdentifier ?? "") { return .dialog }
        if !ThisMac.menuWindows().isEmpty { return .menu }
        if !chrome, drawsPages(running) { return .drawsPages }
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
        let roots = [window] + others()
        var found = walk(roots, query, until: deadline)
        // A row can disappear during the walk. Never fall through to OCR at an old
        // coordinate on the strength of that partial read.
        if followsRows, !found.tree.complete, found.tree.nodes.contains(where: { $0.liveTitle(query, refused: nil) }) {
            // On a busy Mac an answer that is only late counts as none, and one of them spoils the whole reading. The
            // mouse way is out for a row, so waiting holds up nothing else.
            ThisMac.limitAccessibility(to: 1)
            for _ in 0..<3 where !found.tree.complete {
                found = walk(roots, query, until: Date().addingTimeInterval(Self.budget * 3))
            }
            guard found.tree.complete else {
                throw VNCTransportError("what is under the pointer changed; nothing was clicked")
            }
        }
        if chrome {
            guard let index = found.tree.browserControl(query, loaded: { NamedElements.copy(found.elements[$0], "AXLoaded") as? Bool == true }),
                  let shown = found.tree.nodes[index].shown, MacCursor.displays.contains(where: { $0.contains(shown) }),
                  chromeTarget.map({ same($0, found.elements[index]) }) ?? true else { throw PressDecline.kind }
            chromeTarget = found.elements[index]
        }
        if let toolbar {
            let index = try found.tree.toolbarButton(query).get()
            guard same(toolbar, found.elements[index]) else { throw PressDecline.changed }
            guard !ThisMac.refuses(found.tree.texts(of: index)) else { throw PressDecline.risky }
        }
        if let why = judge?(found.tree) { throw why }
        return found
    }

    func read(again element: AXUIElement, _ query: String) -> (tree: NamedTree, elements: [AXUIElement]) {
        walk([element], query, until: Date().addingTimeInterval(Self.budget / 2))
    }

    private func walk(_ roots: [AXUIElement], _ query: String, until deadline: Date) -> (tree: NamedTree, elements: [AXUIElement]) {
        var seen: [CFHashCode: [AXUIElement]] = [:]
        var until = deadline
        return NamedTree.walk(roots, display: display, limit: Self.limit, expired: { Date() > until }, read: { element in
            // A sheet in front is also in its window, and a cell in its column.
            let hash = CFHash(element)
            guard seen[hash]?.contains(where: { CFEqual($0, element) }) != true else {
                return (NamedNode(role: "", hidden: true), [])
            }
            seen[hash, default: []].append(element)
            guard let (node, children) = NamedElements.read(element, query: query, cellValues: cellValues) else { return nil }
            // Native lists and the transcript beside them may both be exposed as groups.
            // Breadth-first traversal can encounter the entire transcript before the first title.
            if until == deadline, node.role == "AXGroup", children.count > 3, node.frame.height >= 200 {
                var names: CFArray?
                if AXUIElementCopyActionNames(element, &names) == .success, let actions = names as? [String],
                   actions.contains("AXScrollDownByPage") || actions.contains("AXScrollUpByPage") {
                    until = deadline.addingTimeInterval(1)
                }
            }
            // The row is there. On a busy Mac a complete read may need longer, and every other way needs longer still.
            if node.liveTitle(query, refused: nil) { until = deadline.addingTimeInterval(followsRows ? 2.5 : 1) }
            return (node, node.role == kAXColumnRole ? [] : children)
        })
    }

    func same(_ one: AXUIElement, _ other: AXUIElement) -> Bool { CFEqual(one, other) }

    func hit(at point: CGPoint) -> [AXUIElement] {
        guard let hit = ThisMac.hitElement(at: point) else { return [] }
        let path = [hit] + (ThisMac.ancestors(of: hit) ?? [])
        if let chromeTarget, !path.contains(where: { same($0, chromeTarget) }) { return [] }
        return path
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
        do { try await prepare?() } catch {
            refusal = error
            return false
        }
        before = await pictures?.take()
        guard before != nil, keeps else { return before != nil }
        screen = try? await ThisMac.capture()
        return screen != nil
    }

    func written(_ query: String) async -> [Written]? { try? await ThisMac.written(query) }

    func shows(_ shown: CGRect) -> Bool {
        before.map { !ClickEffect.isBlank(shown.offsetBy(dx: -box.minX, dy: -box.minY), in: $0) } ?? false
    }

    func checkFront(cellValue: Bool) throws {
        if chrome || cellValue {
            guard cursor != nil, cursor == MacCursor.place, !MacCursor.pressed else { throw PressDecline.changed }
        }
        try ThisMac.checkSiteBeforeInput()
        try ThisMac.checkFront()
        try sure?()
    }
    func show(at point: CGPoint) { ThisMac.pointer.press(at: point) }

    func press(_ element: AXUIElement) -> PressAnswer {
        let answer = PressAnswer(AXUIElementPerformAction(element, kAXPressAction as CFString))
        ThisMac.markInputSent()
        return answer
    }

    func select(_ row: AXUIElement, in table: AXUIElement) -> PressAnswer {
        let answer = PressAnswer(AXUIElementSetAttributeValue(table, kAXSelectedRowsAttribute as CFString, [row] as CFArray))
        ThisMac.markInputSent()
        return answer
    }

    func state(of element: AXUIElement, _ query: String) -> State {
        let read = NamedElements.read(element, query: query)
        // A checkbox's value is a number. Never a field's: those are not pressed.
        let value = ThisMac.attribute(element, kAXValueAttribute).map { String(describing: $0) }
        return State(scene: scene(), title: title(),
                     focused: Same(element: ThisMac.element(ThisMac.attribute(app, kAXFocusedUIElementAttribute))),
                     there: read != nil, says: read.map { [$0.node] } ?? [], value: value,
                     selected: ThisMac.attribute(element, kAXSelectedAttribute) as? Bool)
    }

    func pictureChanged(at point: CGPoint) async -> Bool {
        guard let before, let now = await pictures?.take() else { return false }
        return ClickEffect.changed(before: before, after: now, x: Int(point.x - box.minX), y: Int(point.y - box.minY))
    }

    func title() -> String? { window.flatMap { ThisMac.attribute($0, kAXTitleAttribute) as? String } }

    func look(outside shown: CGRect) async -> (outside: Bool, still: Bool) {
        let focused = focusedWindow()
        let (front, place) = (Same(element: focused), focused.flatMap(ThisMac.frame(of:)) ?? .null)
        let sameWindow = last?.window == front && last?.box == place
        let source = sameWindow ? last?.pictures : front == Same(element: window) && place == box ? pictures
            : Self.pictures(of: pid, at: place)
        let now = await source?.take()
        // What gives no picture may be changing.
        var still = false
        if sameWindow, let was = last?.picture, let now { still = ClickEffect.alike(was, now) }
        last = (front, place, source, now)
        var outside = false
        if front == Same(element: window), let before, let now {
            outside = ClickEffect.changed(before: before, after: now, outside: shown.offsetBy(dx: -box.minX, dy: -box.minY))
        }
        return (outside, still)
    }

    func pause(_ seconds: Double) async throws { try await ThisMac.pause(seconds) }
    var clock: Double { ProcessInfo.processInfo.systemUptime }
}

extension ThisMac {
    private static let pressing = ProcessInfo.processInfo.environment["WRANGLE_DIRECT_PRESS"] != "0"
    private static let tracing = ProcessInfo.processInfo.environment["WRANGLE_CLICK_TRACE"] == "1"
    private static var pressedToolbar = false

    /// The steps up to the next opening. A click by name that starts them may be a press by accessibility; else, and
    /// for all else, the mouse way. `later`: the parts of the request after these. `previous`: the screen before the direct
    /// press that came right before, if one did; what this step names may then still be on its way.
    static func carryOut(_ steps: [VNCBatchStep], first: Int, later: [LocalPart], previous: Framebuffer? = nil) async throws -> Bool {
        guard let step = steps.first, case .click(.says(let query), _, _) = step.action else {
            return try await run(steps, first: first, previous: previous)
        }
        if let near = step.near {
            guard let number = try await partnerNumber(of: query, near: near, step: step, first: first) else { return false }
            var steps = steps
            steps[0].near = nil
            steps[0].number = number
            partner = (query, near)
            defer { partner = nil }
            // The steps after it are looked for anew, as after any click.
            guard try await run([steps[0]], first: first, previous: previous) else { return false }
            partner = nil
            return steps.count == 1 ? true : try await carryOut(Array(steps.dropFirst()), first: first + 1, later: later)
        }
        ThisMac.startStep()
        if let misheard { return try await pressMisheard(misheard, step, number: first) }
        if pressing, let risk = rowRisk, steps.count == 1, later.isEmpty, previous == nil, step.expect == nil,
           step.number == nil || step.number == 1, case .click(_, 1, 1) = step.action {
            limitAccessibility(to: 0.25)
            defer { limitAccessibility(to: nil) }
            do {
                let outcome = try await DirectPress.agentRow(query, world: FrontApp(expected, keeps: false), refused: risk) { box in
                    try await checkAround(box, step, live: true)
                }
                if case .pressed(let remark, _) = outcome {
                    opening = false
                    print(VNCBatchReport.stepLine(number: first, step: step, state: nil, stopped: false) + (remark.map { ", \($0)" } ?? ""))
                    return true
                }
            } catch is PressDecline {
                // No press. The ordinary click gathers all reasons for a question on the full screen.
            } catch let moved as Moved {
                stopped(at: first, by: moved)
                return false
            }
        }
        if said, let done = try await pressSaid(query, step, number: first) { return done }
        let rest = Array(steps.dropFirst())
        var screen: Framebuffer?
        var trace = PressTrace()
        var outcome = PressOutcome.mouse(.off)
        if let why = PressRules.declines(steps, on: pressing, agent: strict, answered: checkOnly || !allowedAsks.isEmpty) {
            outcome = .mouse(why)
        } else {
            // An app that does not answer must not hold up the mouse way.
            limitAccessibility(to: 0.25)
            defer { limitAccessibility(to: nil) }
            do {
                let next = PressRules.nextClick(in: rest + later.flatMap { part -> [VNCBatchStep] in
                    if case .steps(let steps, _) = part { steps } else { [] }
                })
                let deadline = Date().addingTimeInterval(previous == nil ? 0 : PressRules.patience)
                while true {
                    trace = PressTrace()
                    let app = FrontApp(expected, keeps: !rest.isEmpty)
                    app.cellValues = rest.isEmpty && later.isEmpty && previous == nil && opening
                    // What is typed next goes to a list only after the mouse clicked there.
                    outcome = try await DirectPress.run(
                        query, rows: rest.isEmpty && later.isEmpty,
                        alone: rest.isEmpty && later.isEmpty && previous == nil && opening,
                        sound: NamedElements.bySound ? DirectPress.Sound(groups: NamedElements.groups) : nil,
                        next: next, in: app, lap: { trace.add($0, $1) })
                    screen = app.screen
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
            if !why.leavesSound { NamedElements.bySound = false }
            let began = Date()
            stages = trace
            pressedToolbar = false
            lapped = began
            defer {
                stages.add(pressedToolbar ? "total" : "mouse", Int(Date().timeIntervalSince(began) * 1000))
                if tracing { print(stages.line(mouse: pressedToolbar ? nil : why)) }
            }
            defer { endWebClick() }
            // An app that draws web pages, with nothing against a press but that.
            if why == .drawsPages, rest.isEmpty, later.isEmpty, previous == nil,
                let done = try await clickByName(query, step, number: first) { return done }
            return try await run(steps, first: first, previous: previous)
        case .turnedOff:
            print(line("STOPPED: what has that name is turned off"))
            return false
        case .pressed(let remark, let sounded):
            if tracing { print(trace.line(mouse: nil)) }
            print(line(nil) + (remark.map { ", \($0)" } ?? ""))
            if let sounded { print(NamedElements.heard(query, clicked: sounded)) }
            opening = false
            guard !rest.isEmpty || !later.isEmpty else { return true }
            guard remark == nil else {
                print("step \(first + 1) STOPPED: the click before it may not have worked")
                return false
            }
            guard let next = rest.first else { return true }
            // The press settled before a click; a key needs the app to have moved its focus.
            let clicks = if case .click = next.action { true } else { false }
            try await pause(step.wait ?? (clicks ? 0 : 0.2))
            return try await carryOut(rest, first: first + 1, later: later, previous: screen)
        }
    }
}

// MARK: Presses with rules of their own

extension ThisMac {
    /// The page search found a native control. Require the same unique result again after taking the proof picture.
    static func pressChrome(_ query: String, step: VNCBatchStep, number: Int) async throws -> Bool? {
        guard pressing, Browsers.isKnown(NSRunningApplication(processIdentifier: expected)?.bundleIdentifier) else { return nil }
        let app = FrontApp(expected, keeps: false)
        app.chrome = true
        app.sure = {
            guard app.blocked() == nil, !passwordFocused() else { throw PressDecline.dialog }
            _ = try app.read(query)
        }
        defer { app.sure = nil }
        let outcome: PressOutcome
        do {
            outcome = try await DirectPress.run(query, rows: false, in: app, lap: { stages.add($0, $1) })
        } catch let moved as Moved {
            stopped(at: number, by: moved)
            return false
        }
        guard case .pressed(let remark, _) = outcome else { return nil }
        pressedToolbar = true
        opening = false
        print(VNCBatchReport.stepLine(number: number, step: step, state: nil, stopped: false) + (remark.map { ", \($0)" } ?? ""))
        return true
    }

    /// `--misheard`: the press or nothing. Not pressed, the request goes to the agent as it was heard, so this looks once and
    /// neither takes a picture of the screen nor reads one.
    private static func pressMisheard(_ click: MisheardClick, _ step: VNCBatchStep, number: Int) async throws -> Bool {
        var trace = PressTrace()
        var outcome = PressOutcome.mouse(.off)
        var name = click.name
        if pressing {
            limitAccessibility(to: 0.25)
            defer { limitAccessibility(to: nil) }
            let app = FrontApp(expected, keeps: false)
            app.judge = { tree in
                switch tree.plain(click, groups: NamedElements.groups) {
                case .failure(let why): return why
                case .success(let index):
                    name = tree.written(click.name, in: index)
                    return nil
                }
            }
            do {
                outcome = try await DirectPress.run(click.name, rows: true, in: app, lap: { trace.add($0, $1) })
            } catch let moved as Moved {
                stopped(at: number, by: moved)
                return false
            }
        }
        guard case .pressed(let remark, _) = outcome else {
            let why = if case .mouse(let why) = outcome { why } else { PressDecline.disabled }
            if tracing { print(trace.line(notPressed: why)) }
            unfound = true
            return false
        }
        if tracing { print(trace.line(mouse: nil)) }
        print(VNCBatchReport.stepLine(number: number, step: step, state: nil, stopped: false) + (remark.map { ", \($0)" } ?? ""))
        print(NamedElements.heard(click.heard, clicked: name))
        return true
    }

    /// The ordinary agent search and all of preInput have already checked the full picture and the
    /// name of this icon. Pin the press to that very button, without summoning a tooltip over it.
    static func pressToolbar(_ picked: NamedElements.Picked, step: VNCBatchStep) async throws -> PressOutcome {
        guard pressing, role(picked.control) == kAXButtonRole, let box = frame(of: picked.control),
              ancestors(of: picked.control)?.contains(where: { role($0) == kAXToolbarRole }) == true
        else { return .mouse(.kind) }
        let app = FrontApp(expected, keeps: false)
        app.toolbar = picked.control
        app.prepare = {
            app.sure = try await checkAround(box, step, toolbar: picked.control)
        }
        defer { app.prepare = nil }
        let outcome = try await DirectPress.run(picked.query, rows: false, in: app, lap: { stages.add($0, $1) })
        if let refusal = app.refusal { throw refusal }
        if case .pressed = outcome { pressedToolbar = true }
        // Once checkAround replaced the full OCR with a strip, don't restart a mouse search on that strip.
        if case .mouse = outcome, app.sure != nil { throw PressDecline.changed }
        return outcome
    }

    /// `--said`: a click of the agent's on a name the user said. Every check of the agent's clicks runs, on the text of
    /// the screen around the control instead of all of it. Nil when the mouse is to do it, and nothing was sent then.
    private static func pressSaid(_ query: String, _ step: VNCBatchStep, number: Int) async throws -> Bool? {
        guard PressRules.declines([step], on: pressing, agent: false, answered: checkOnly || !allowedAsks.isEmpty) == nil else { return nil }
        limitAccessibility()
        var trace = PressTrace()
        let app = FrontApp(expected, keeps: false)
        var box: CGRect?
        app.judge = { tree in
            switch tree.plain(query, rows: false) {
            case .failure(let why): return why
            case .success(let index):
                box = tree.nodes[index].shown
                return refuses(tree.texts(of: index)) ? .risky : nil
            }
        }
        app.prepare = {
            guard let box else { throw PressDecline.covered }
            let began = Date()
            app.sure = try await checkAround(box, step)
            trace.add("agent's checks", Int(Date().timeIntervalSince(began) * 1000))
        }
        let outcome: PressOutcome
        do {
            outcome = try await DirectPress.run(query, rows: false, in: app, lap: { trace.add($0, $1) })
            if let refusal = app.refusal, !(refusal is PressDecline) { throw refusal }
        } catch let moved as Moved {
            stopped(at: number, by: moved)
            return false
        }
        guard case .pressed(let remark, _) = outcome else {
            let why = if let why = app.refusal as? PressDecline { why } else if case .mouse(let why) = outcome { why } else { PressDecline.disabled }
            if tracing { print(trace.line(notPressed: why)) }
            return nil
        }
        opening = false
        if tracing { print(trace.line(mouse: nil)) }
        print(VNCBatchReport.stepLine(number: number, step: step, state: nil, stopped: false) + (remark.map { ", \($0)" } ?? ""))
        return true
    }
}
