import ApplicationServices
import VNCCore

/// Finds what to click by its accessibility name in the front window, when the screen's text does not show it.
@MainActor
enum NamedElements {
    /// The element a click was aimed at by name, kept until the click: it is read again right before the button
    /// goes down.
    struct Picked {
        let element: AXUIElement
        let control: AXUIElement
        let query: String
        let point: CGPoint
        let texts: [String]
        /// Set for a click that found its name first and read only the control: it must be the very same, and nothing
        /// unclear may be over it.
        var target: NamedTarget?
        var beside: WebText?
        var neighbours: [CGRect] = []
        var ordinary = false
    }

    static var picked: Picked?
    /// `--by-sound`, from Wrangle Voice for one plain click, or one app to open or hide: a name that is nowhere may have
    /// been heard wrongly.
    static var bySound = false
    /// Off with `--no-groups`, for an app where the label of a group may be a message.
    static var groups = true
    /// The name clicked in place of the words heard, and the names that came near when none was.
    static var sounded: (heard: String, name: String)?
    static var near: [String] = []
    /// What Wrangle Voice shows for it (Plan.report).
    static func heard(_ words: String, clicked name: String) -> String {
        "Heard “\(FocusGuard.quoteLine(words))”, clicked “\(FocusGuard.quoteLine(name))”"
    }
    private static let budget: TimeInterval = 1.5
    private static let limit = 4000

    private static let names = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXHiddenAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    /// Where the value is what the element shows.
    private static let valued: Set<String> = ["AXStaticText", "AXHeading", "AXPopUpButton", "AXButton", "AXLink"]

    static func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func read(_ element: AXUIElement, query: String, cellValues: Bool = false) -> (node: NamedNode, children: [AXUIElement])? {
        var copied: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &copied) == .success,
            let values = copied as? [AnyObject], values.count == names.count
        else { return nil }
        let role = values[0] as? String ?? ""
        var said = [values[2], values[3]].compactMap { $0 as? String }
        var value = ""
        // Never of a field: that is the user's own text.
        if !FocusGuard.textRoles.contains(role), valued.contains(role) || (cellValues && role == "AXCell") || !FocusGuard.nonBlank(said).isEmpty {
            value = copy(element, kAXValueAttribute) as? String ?? ""
        }
        var inputLabels: [String] = []
        if role == "AXButton", !query.isEmpty {
            let raw = copy(element, "AXUserInputLabels") as? [Any] ?? []
            inputLabels = FocusGuard.nonBlank(raw.compactMap { $0 as? String })
            said += inputLabels
        }
        if valued.contains(role), !value.isEmpty { said.append(value) }
        var origin = CGPoint.zero
        var size = CGSize.zero
        if let position = axValue(values[5]) { AXValueGetValue(position, .cgPoint, &origin) }
        if let extent = axValue(values[6]) { AXValueGetValue(extent, .cgSize, &size) }
        var node = NamedNode(role: role, subrole: values[1] as? String ?? "", names: said, value: value,
                             help: values[4] as? String ?? "", frame: CGRect(origin: origin, size: size), hidden: values[7] as? Bool ?? false,
                             enabled: values[8] as? Bool ?? true)
        node.inputLabels = inputLabels
        node.valueIsName = valued.contains(role) && !value.isEmpty
        if FocusGuard.dialogSubroles.contains(node.subrole) {
            node.modal = copy(element, kAXModalAttribute) as? Bool == true
        }
        node.titled = values[2] as? String == said.first && !FocusGuard.nonBlank(Array(said.prefix(1))).isEmpty
        // An empty query looks for no name.
        if !query.isEmpty, NamedTree.mayPress(query, node) {
            var actions: CFArray?
            if AXUIElementCopyActionNames(element, &actions) == .success, let names = actions as? [String] {
                node.presses = names.contains(kAXPressAction)
                node.scrollsByPage = names.contains("AXScrollDownByPage") || names.contains("AXScrollUpByPage")
                if role == "AXGenericElement" || (role == "AXStaticText" && node.scrollsByPage), values[8] as? Bool != true {
                    node.enabled = false
                }
            }
        }
        return (node, values[9] as? [AXUIElement] ?? [])
    }

    /// What the front window's buttons without words are called, for an agent that has only a picture. A window too big to
    /// read in time gives what was read.
    static func wordless(in app: AXUIElement, display: CGRect, budget: TimeInterval) -> (found: [NamedTree.Wordless], ready: Bool) {
        guard let window = element(copy(app, kAXFocusedWindowAttribute)) else { return ([], true) }
        let deadline = Date().addingTimeInterval(budget)
        let tree = walk([window], display: display, query: "", budget: budget * 0.7).tree
        return (tree.wordless(expired: { Date() > deadline }), !tree.awaitsPage)
    }

    static func walk(_ roots: [AXUIElement], display: CGRect, query: String,
                     budget: TimeInterval = budget, document: Bool = false, visibleFirst: Bool = false) -> (tree: NamedTree, elements: [AXUIElement]) {
        let deadline = Date().addingTimeInterval(budget)
        return NamedTree.walk(roots, display: display, limit: document ? 2 * limit : limit,
                              includeOffscreenRows: document, visibleFirst: visibleFirst, expired: { Date() > deadline },
                              read: { read($0, query: query) })
    }

    /// Looks in the app's focused window and its open context menu. `places` is where the screen says the words
    /// already, when it says them more than once. `bySound`: the last look, with nothing of that name.
    static func find(_ query: String, number: Int? = nil, in app: AXUIElement, places: [VNCSaysMatch], strict: Bool, display: CGRect,
                     scale: Double, bySound: Bool = false, reach: WebReach? = nil, reviewText: Bool = false) -> NamedFind {
        let menus = (copy(app, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            .filter { copy($0, kAXRoleAttribute) as? String == kAXMenuRole }
        return find(query, number: number, window: element(copy(app, kAXFocusedWindowAttribute)), menus: menus, places: places,
                    strict: strict, display: display, scale: scale, bySound: bySound && self.bySound && !strict,
                    reach: menus.isEmpty && !strict && places.isEmpty && number == nil ? reach : nil, reviewText: reviewText)
    }

    /// The same in one window, such as a system dialog. Nil when it cannot be read.
    static func find(_ query: String, number: Int? = nil, window: AXUIElement?, menus: [AXUIElement] = [], places: [VNCSaysMatch],
                     strict: Bool, display: CGRect, scale: Double, bySound: Bool = false, reach: WebReach? = nil,
                     reviewText: Bool = false) -> NamedFind {
        picked = nil
        sounded = nil
        near = []
        guard let window else { return NamedFind(.none, note: "its window cannot be read by accessibility") }
        let started = Date()
        let (tree, elements) = walk([window] + menus, display: display, query: query, visibleFirst: reach != nil)
        func match(_ index: Int) -> VNCSaysMatch {
            let box = tree.nodes[index].shown ?? .zero
            let x = Int((box.minX - display.minX) * scale), y = Int((box.minY - display.minY) * scale)
            let w = Int(box.width * scale), h = Int(box.height * scale)
            return VNCSaysMatch(text: FocusGuard.quoteLine(tree.name(of: index, for: query)), exact: true,
                                x: x, y: y, w: w, h: h, lineX: x, lineY: y, lineW: w, lineH: h)
        }
        // Checked again before the click by the name it has, not by the words heard.
        func pick(_ index: Int, _ query: String) -> NamedFind {
            let found = match(index)
            picked = Picked(element: elements[index], control: elements[tree.control(of: index) ?? index], query: query,
                            point: CGPoint(x: display.minX + Double(found.centerX) / scale,
                                           y: display.minY + Double(found.centerY) / scale),
                            texts: tree.texts(of: index))
            return NamedFind(.found(found))
        }
        guard places.isEmpty else {
            let points = places.map {
                CGPoint(x: display.minX + Double($0.centerX) / scale, y: display.minY + Double($0.centerY) / scale)
            }
            if reviewText, !strict {
                if menus.isEmpty, ThisMac.menuWindows().isEmpty,
                    let text = tree.besideText(query, loaded: { copy(elements[$0], "AXLoaded") as? Bool == true },
                                              inert: { inert(elements[$0]) }), text.accounts(for: points, readingControl: false) {
                    let found = pick(text.target.index, query)
                    picked?.target = text.target
                    return found
                }
                if tree.competingOnPage(query) {
                    return NamedFind(.ambiguous(places), refused: tree.warning(query) != nil, numbered: true)
                }
                // Nothing speaks against the one line that says just this.
                if case .found(let line) = VNCSays.choose(matches: places, previous: []) { return NamedFind(.found(line)) }
            }
            return tree.settle(query, among: points).map { pick($0, query) }
                ?? NamedFind(.ambiguous(places), refused: tree.warning(query) != nil, numbered: true)
        }
        switch tree.choose(query, strict: strict) {
        case .found(let index) where [nil, 1, -1].contains(number): return pick(index, query)
        case .found(let index): return NamedFind(.ambiguous([match(index)]), numbered: true)
        case .several(let found):
            let found = tree.inOrder(found)
            if let number, tree.complete, let index = number == -1 ? found.last : found.dropFirst(number - 1).first {
                return pick(index, query)
            }
            return NamedFind(.ambiguous(found.map(match)), numbered: tree.complete)
        case .none(let note):
            if let reach, tree.nodes.contains(where: { $0.role == "AXWebArea" && $0.shown != nil }) {
                // A long article can exceed the ordinary search limit. Read its offscreen table rows too:
                // finding one link in part of the document cannot justify moving the page.
                let remaining = tree.remainingSearchBudget(budget, spent: Date().timeIntervalSince(started))
                let whole = tree.readEntireDocument ? (tree, elements)
                    : walk([window], display: display, query: query, budget: remaining, document: true)
                if reach.consider(query, tree: whole.0, elements: whole.1) { return NamedFind(.none, note: note) }
            }
            guard bySound else { return NamedFind(.none, note: note) }
            let sound = tree.bySound(query, groups: groups)
            if let (index, name) = sound.found {
                sounded = (query, name)
                return pick(index, name)
            }
            near = sound.near.map { FocusGuard.quoteLine($0) }
            return NamedFind(.none, note: note)
        case .refused(let note): return NamedFind(.none, note: note, refused: true)
        }
    }

    private static func inert(_ element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success, let list = actions as? [String],
            !list.contains(kAXPressAction) else { return false }
        var labels: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXServesAsTitleForUIElementsAttribute as CFString, &labels) {
        case .attributeUnsupported, .noValue: return true
        case .success: return (labels as? [AXUIElement])?.isEmpty == true
        default: return false
        }
    }

    /// The one control on a page that the words can mean, with nothing over it. Reads all windows of the app that may show.
    static func certain(_ query: String, in app: AXUIElement, stack: [CGRect], display: CGRect) -> Result<Picked, NamesDecline> {
        picked = nil
        sounded = nil
        near = []
        guard let window = element(copy(app, kAXFocusedWindowAttribute)), let front = ThisMac.frame(of: window)
        else { return .failure(.unreadable) }
        let others = (copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            !CFEqual($0, window) && copy($0, kAXMinimizedAttribute) as? Bool != true
        }
        // One whose place is not known is read too.
        let showing = NamesFirst.uncovered(others.map { ThisMac.frame(of: $0) ?? .null }, by: front, stack: stack).map { others[$0] }
        let scrolled = WebReach.scrolled != nil
        let (tree, elements) = walk([window] + showing, display: display, query: query,
                                    budget: scrolled ? budget : 0.5, document: scrolled, visibleFirst: !scrolled)
        if !scrolled, showing.isEmpty, tree.pageDialogs.isEmpty {
            firstPage = (window, query, tree, elements, .now)
        }
        if scrolled, !tree.readEntireDocument { return .failure(.cutShort) }
        let loaded = { (index: Int) in copy(elements[index], "AXLoaded") as? Bool == true }
        var result = tree.certain(query, loaded: loaded)
        var beside: WebText?
        if case .failure(let why) = result, [.several, .risky, .disabled, .kind].contains(why) {
            let seen = tree.rivals(query).filter { index in
                guard let box = tree.nodes[index].shown, let hit = ThisMac.hitElement(at: CGPoint(x: box.midX, y: box.midY))
                else { return false }
                return climbs(from: hit, to: elements[index])
            }
            // A second one that nothing shows, such as a folded menu's, is no rival.
            if seen.contains(where: { one in seen.contains { $0 != one && tree.nodes[$0].role == tree.nodes[one].role } }) {
                return .failure(.contested)
            }
        }
        if !scrolled, case .failure(let why) = result, why == .kind || why == .several,
            let text = tree.besideText(query, loaded: loaded, inert: { inert(elements[$0]) }) {
            beside = text
            result = .success(text.target)
        } else if !scrolled, case .failure(let why) = result, why == .kind || why == .several, tree.competingOnPage(query) {
            return .failure(.competing)
        }
        // A hint to skip waiting for text, never permission to scroll. A second window can
        // have skipped rows, so read the front document alone if needed. After a whole-screen
        // miss find() must build a fresh tree and check the destination again.
        if !scrolled, case .failure(.noName) = result, tree.mayReach(query) {
            let page = showing.isEmpty && tree.readEntireDocument ? (tree, elements)
                : walk([window], display: display, query: query, budget: 0.5, document: true)
            if WebReach().consider(query, tree: page.0, elements: page.1) { return .failure(.offscreen) }
        }
        switch result {
        case .failure(.noName) where tree.needsPortrait(query, loaded: { copy(elements[$0], "AXLoaded") as? Bool == true }):
            return .failure(.portrait)
        case .failure(let why): return .failure(why)
        case .success(let target):
            var found = Picked(element: elements[target.index], control: elements[target.control], query: query, point: target.point,
                               texts: tree.texts(of: target.index), target: target, beside: beside, neighbours: tree.neighbours(of: target))
            if let scroll = WebReach.scrolled, !scroll.matches(found) { return .failure(.changed) }
            let middle = ThisMac.hitElement(at: target.point)
            guard let middle, isReached(found, by: middle, display: display)
            else { return .failure(.missedMiddle(whole: target.requiresWhole, answered: middle != nil)) }
            found.ordinary = ordinary(tree, elements, at: target.point, refused: nil)
            return .success(found)
        }
    }

    static var firstPage: (window: AXUIElement, query: String, tree: NamedTree, elements: [AXUIElement], at: ContinuousClock.Instant)?

    // Sticky and overflowing children can paint outside an offscreen container.
    // An unexpected neighbour, or an unanswered probe, needs the careful path.
    private static func ordinary(_ tree: NamedTree, _ elements: [AXUIElement], at point: CGPoint,
                                 refused: NSRegularExpression?) -> Bool {
        guard tree.ordinary(at: point, refused: refused, address: { copy(elements[$0], kAXURLAttribute) as? URL }) else { return false }
        guard tree.deferred else { return true }
        guard let index = tree.nodes.indices.last(where: { tree.nodes[$0].shown?.contains(point) == true }),
              let box = tree.nodes[tree.control(of: index) ?? index].shown else { return false }
        let nearby = tree.nodes.indices.filter { tree.nodes[$0].shown.map { LookOnce.nearby(box, $0) } == true }
        let dy = min(12, box.height / 2)
        for probe in [CGPoint(x: box.minX - 8, y: box.midY), CGPoint(x: box.maxX + 8, y: box.midY),
                      CGPoint(x: box.midX, y: box.minY - dy), CGPoint(x: box.midX, y: box.maxY + dy)] {
            guard let hit = ThisMac.hitElement(at: probe), nearby.contains(where: { CFEqual(elements[$0], hit) }) else { return false }
        }
        return true
    }

    // Scoped to one click. Reuse the first walk only while the same real
    // control still receives the hit; a backdrop or dialog needs a fresh walk.
    struct PageCheck {
        let window: AXUIElement
        let hit: AXUIElement
        let point: CGPoint
        let words: String
        let ordinary: Bool
    }
    static var pageCheck: PageCheck?

    /// OCR can see through a cover. It must not overrule a known control at
    /// this position, nor choose the background of a web dialog.
    static func checkPage(_ words: String, at point: CGPoint, in app: AXUIElement, display: CGRect,
                          refused: NSRegularExpression?) throws -> Bool {
        func stop(_ reason: NamesDecline) -> VNCTransportError {
            VNCTransportError("\(reason.rawValue); nothing was clicked")
        }
        guard let window = element(copy(app, kAXFocusedWindowAttribute)) else { throw stop(.unreadable) }
        var hit = ThisMac.hitElement(at: point)
        if let pageCheck, pageCheck.point == point, pageCheck.words == words,
            CFEqual(pageCheck.window, window), let hit, CFEqual(pageCheck.hit, hit) {
            return pageCheck.ordinary
        }
        pageCheck = nil
        let tree: NamedTree, elements: [AXUIElement]
        if let firstPage, firstPage.query == words, CFEqual(firstPage.window, window),
            firstPage.at.duration(to: .now) < .seconds(1), let hit,
            firstPage.tree.nodes.indices.contains(where: { i in
                let node = firstPage.tree.nodes[i]
                guard node.shown?.contains(point) == true, NamedTree.names(words, node),
                      let control = firstPage.tree.control(of: i) else { return false }
                return climbs(from: hit, to: firstPage.elements[control])
            }) {
            (tree, elements) = (firstPage.tree, firstPage.elements)
        } else {
            (tree, elements) = walk([window], display: display, query: words, visibleFirst: true)
            hit = ThisMac.hitElement(at: point)
        }
        firstPage = nil
        let dialogs = tree.pageDialogs
        func real(_ hit: AXUIElement) -> Bool {
            let role = ThisMac.role(hit)
            let named = role == "AXGroup" && !FocusGuard.nonBlank([kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                copy(hit, $0) as? String
            }).isEmpty
            return tree.realPageHit(role: role, subrole: copy(hit, kAXSubroleAttribute) as? String, named: named)
        }
        // A wrapped link can have an empty middle. Check the OCR point, including
        // when two controls have the same name and an ordinal picked one of them.
        let candidates: [Int]
        switch tree.choose(words, strict: ThisMac.strict) {
        case .found(let index): candidates = [index]
        case .several(let indices): candidates = indices
        default: candidates = tree.nodes.indices.filter { NamedTree.names(words, tree.nodes[$0]) }
        }
        let labels = candidates.filter { !dialogs.contains($0) && tree.nodes[$0].role != "AXWebArea" }
        let controls = labels.compactMap { tree.control(of: $0) }.filter {
            tree.nodes[$0].shown?.contains(point) == true && inPage(elements[$0])
        }
        if !controls.isEmpty || !dialogs.isEmpty {
            for _ in 0..<3 where hit == nil {
                usleep(50_000)
                hit = ThisMac.hitElement(at: point)
            }
            guard let hit else { throw stop(.unreadable) }
            let reachesControl = controls.contains { climbs(from: hit, to: elements[$0]) }
            if !controls.isEmpty && !reachesControl { throw stop(.covered) }
            if !dialogs.isEmpty {
                let inside = dialogs.contains { tree.nodes[$0].shown?.contains(point) == true && climbs(from: hit, to: elements[$0]) }
                let reachesWords = reachesControl || real(hit) || labels.contains {
                    tree.nodes[$0].shown?.contains(point) == true && climbs(from: hit, to: elements[$0])
                }
                guard tree.dialogAllows(hitInside: inside, reachesWords: reachesWords) else { throw stop(.pageDialog) }
            }
        }
        let ordinary = ordinary(tree, elements, at: point, refused: refused)
        if dialogs.isEmpty, let hit, real(hit), !controls.isEmpty {
            pageCheck = PageCheck(window: window, hit: hit, point: point, words: words, ordinary: ordinary)
        }
        return ordinary
    }

    /// Reads the picked element again: it must still be there, still have that name, and be what a click there
    /// reaches. Returns everything it says now and said when picked. Throws when it is not the same any more.
    static func check(_ picked: Picked, hit: AXUIElement?, display: CGRect) throws -> (texts: [String], box: CGRect) {
        let (tree, elements) = walk([picked.control], display: display, query: picked.query)
        if let target = picked.target {
            guard WebReach.scrolled?.matches(picked) != false,
                tree.stands(target, picked.query), elements.contains(where: { CFEqual($0, picked.element) })
            else { throw NamesDecline.changed }
            guard let hit, isReached(picked, by: hit, display: display) else { throw NamesDecline.covered }
            return (picked.texts, target.box)
        }
        guard let index = elements.firstIndex(where: { CFEqual($0, picked.element) }),
            let shown = tree.nodes[index].shown, shown.contains(picked.point),
            NamedTree.names(picked.query, tree.nodes[index])
        else { throw VNCTransportError("what has that name moved or went away; nothing was clicked") }
        guard tree.complete else { throw VNCTransportError("what has that name cannot be read whole; nothing was clicked") }
        guard let hit, isReached(picked, by: hit, display: display) else {
            throw VNCTransportError("something else is over what has that name; nothing was clicked")
        }
        // What a row or a card says beside the name, such as a message, is not the name's. The agent asks about it.
        let box = NamedTree.holdsMore(tree.nodes[0].role) && !ThisMac.strict ? shown : tree.nodes[0].frame
        return (picked.texts + tree.texts(of: index).filter { !picked.texts.contains($0) }, box.isEmpty ? shown : box)
    }

    /// The element under the point is in the picked control, or is something around it. On a web page that is not enough
    /// to know that nothing covers it: a page answers for whatever it does not tell of.
    private static func isReached(_ picked: Picked, by hit: AXUIElement, display: CGRect) -> Bool {
        if climbs(from: hit, to: picked.control) { return true }
        // Something around it answers for a cover the page does not tell of. A picture that says nothing of where it is may
        // be the control's own only when that shows no text.
        if let target = picked.target, !target.wordless || !isDrawing(hit) { return false }
        let around = climbs(from: picked.element, to: hit)
        guard around || isDrawing(hit) else { return false }
        if around, !inPage(picked.control) { return true }
        return pid(of: hit) == pid(of: picked.control) && isOver(picked, display: display)
    }

    private static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    static func inPage(_ control: AXUIElement) -> Bool {
        var node: AXUIElement? = control
        for _ in 0..<60 {
            guard let here = node else { return false }
            if copy(here, kAXRoleAttribute) as? String == "AXWebArea" { return true }
            node = element(copy(here, kAXParentAttribute))
        }
        return false
    }

    /// Safari gives an SVG picture on a page as a page of its own, empty, in no window and with no place, so nothing says
    /// what it is on: then `isOver` tells.
    private static func isDrawing(_ hit: AXUIElement) -> Bool {
        guard copy(hit, kAXRoleAttribute) as? String == "AXWebArea", (copy(hit, kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty,
            let around = element(copy(hit, kAXParentAttribute))
        else { return false }
        return copy(around, kAXRoleAttribute) as? String == kAXScrollAreaRole && copy(around, kAXParentAttribute) == nil
    }

    /// Whether the picked control is all there is under the pointer: its window is the one on top there, and that window
    /// tells of nothing else at that place.
    private static func isOver(_ picked: Picked, display: CGRect) -> Bool {
        // What is under the pointer is known to be this app's, so another app's window is not over it: Notification Center,
        // for one, has a see-through window over the whole screen while it shows anything.
        // The window's app: a page may be another process of it.
        guard let window = element(copy(picked.control, kAXWindowAttribute)), let frame = ThisMac.frame(of: window),
            let pid = pid(of: window),
            let top = ThisMac.topBounds(at: picked.point, of: pid), abs(top.minX - frame.minX) < 2, abs(top.minY - frame.minY) < 2,
            abs(top.width - frame.width) < 2, abs(top.height - frame.height) < 2
        else { return false }
        let (tree, elements) = walk([window], display: display, query: picked.query)
        guard let control = elements.firstIndex(where: { CFEqual($0, picked.control) }) else { return false }
        return tree.alone(control, at: picked.point)
    }

    private static func climbs(from start: AXUIElement, to end: AXUIElement) -> Bool {
        var node = start
        for _ in 0..<60 {
            if CFEqual(node, end) { return true }
            guard let parent = element(copy(node, kAXParentAttribute)) else { return false }
            node = parent
        }
        return false
    }
}
