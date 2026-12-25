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

    private static func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func read(_ element: AXUIElement, query: String) -> (node: NamedNode, children: [AXUIElement])? {
        var copied: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &copied) == .success,
            let values = copied as? [AnyObject], values.count == names.count
        else { return nil }
        let role = values[0] as? String ?? ""
        var said = [values[2], values[3]].compactMap { $0 as? String }
        var value = ""
        // Never of a field: that is the user's own text.
        if !FocusGuard.textRoles.contains(role), valued.contains(role) || !FocusGuard.nonBlank(said).isEmpty {
            value = copy(element, kAXValueAttribute) as? String ?? ""
        }
        if valued.contains(role), !value.isEmpty { said.append(value) }
        var origin = CGPoint.zero
        var size = CGSize.zero
        if let position = axValue(values[5]) { AXValueGetValue(position, .cgPoint, &origin) }
        if let extent = axValue(values[6]) { AXValueGetValue(extent, .cgSize, &size) }
        var node = NamedNode(role: role, subrole: values[1] as? String ?? "", names: said, value: value,
                             help: values[4] as? String ?? "", frame: CGRect(origin: origin, size: size), hidden: values[7] as? Bool ?? false,
                             enabled: values[8] as? Bool ?? true)
        if NamedTree.mayPress(query, node) {
            var actions: CFArray?
            node.presses = AXUIElementCopyActionNames(element, &actions) == .success
                && (actions as? [String])?.contains(kAXPressAction) == true
        }
        return (node, values[9] as? [AXUIElement] ?? [])
    }

    private static func walk(_ roots: [AXUIElement], display: CGRect, query: String) -> (tree: NamedTree, elements: [AXUIElement]) {
        let deadline = Date().addingTimeInterval(budget)
        return NamedTree.walk(roots, display: display, limit: limit, expired: { Date() > deadline },
                              read: { read($0, query: query) })
    }

    /// Looks in the app's focused window and its open context menu. `places` is where the screen says the words
    /// already, when it says them more than once. `bySound`: the last look, with nothing of that name.
    static func find(_ query: String, in app: AXUIElement, places: [VNCSaysMatch], strict: Bool, display: CGRect,
                     scale: Double, bySound: Bool = false) -> NamedFind {
        let menus = (copy(app, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            .filter { copy($0, kAXRoleAttribute) as? String == kAXMenuRole }
        return find(query, window: element(copy(app, kAXFocusedWindowAttribute)), menus: menus, places: places,
                    strict: strict, display: display, scale: scale, bySound: bySound && self.bySound && !strict)
    }

    /// The same in one window, such as a system dialog. Nil when it cannot be read.
    static func find(_ query: String, window: AXUIElement?, menus: [AXUIElement] = [], places: [VNCSaysMatch],
                     strict: Bool, display: CGRect, scale: Double, bySound: Bool = false) -> NamedFind {
        picked = nil
        sounded = nil
        near = []
        guard let window else { return NamedFind(.none, note: "its window cannot be read by accessibility") }
        let (tree, elements) = walk([window] + menus, display: display, query: query)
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
            return tree.settle(query, among: points).map { pick($0, query) }
                ?? NamedFind(.ambiguous(places), refused: tree.warning(query) != nil, numbered: true)
        }
        switch tree.choose(query, strict: strict) {
        case .found(let index): return pick(index, query)
        case .several(let found): return NamedFind(.ambiguous(found.map(match)))
        case .none(let note):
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

    /// Reads the picked element again: it must still be there, still have that name, and be what a click there
    /// reaches. Returns everything it says now and said when picked. Throws when it is not the same any more.
    static func check(_ picked: Picked, hit: AXUIElement?, display: CGRect) throws -> [String] {
        let (tree, elements) = walk([picked.control], display: display, query: picked.query)
        guard let index = elements.firstIndex(where: { CFEqual($0, picked.element) }),
            let shown = tree.nodes[index].shown, shown.contains(picked.point),
            NamedTree.names(picked.query, tree.nodes[index])
        else { throw VNCTransportError("what has that name moved or went away; nothing was clicked") }
        guard tree.complete else { throw VNCTransportError("what has that name cannot be read whole; nothing was clicked") }
        guard let hit, related(hit, to: picked) else {
            throw VNCTransportError("something else is over what has that name; nothing was clicked")
        }
        return picked.texts + tree.texts(of: index).filter { !picked.texts.contains($0) }
    }

    /// The element under the point is in the picked control, or is something around it.
    private static func related(_ hit: AXUIElement, to picked: Picked) -> Bool {
        climbs(from: hit, to: picked.control) || climbs(from: picked.element, to: hit)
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
