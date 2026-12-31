import Foundation

extension NamedNode {
    public func liveTitle(_ query: String, refused: NSRegularExpression?) -> Bool {
        let titles = valueIsName && names.last == value ? Array(names.dropLast()) : names
        let labels = FocusGuard.nonBlank(titles)
        let exact = FocusGuard.nonBlank(inputLabels)
        let wanted = exact.isEmpty ? labels : exact
        return (role == "AXButton" || role == "AXGenericElement" || (role == "AXStaticText" && scrollsByPage))
            && enabled && presses && !hidden && !wanted.isEmpty
            && wanted.allSatisfy { VNCSays.normalize($0) == VNCSays.normalize(query) }
            && LookOnce.harmless(labels + exact + [value, help, query], address: nil, refused: refused)
    }
}

extension DirectPress {
    /// A strict click has extra checks tied to the box. Repeat those checks after every re-aim.
    @MainActor
    public static func agentRow<World: PressWorld>(_ query: String, world: World, refused: NSRegularExpression,
                                                  check: @escaping (CGRect) async throws -> () throws -> Void) async throws -> PressOutcome? {
        let scene = world.scene()
        guard world.blocked() == nil, let (tree, elements) = try? world.read(query),
              let row = tree.liveRow(query, refused: refused), let box = tree.nodes[row.index].shown else { return nil }
        return try await pressLiveRow(query, world: world, list: elements[row.list], scene: scene, first: elements[row.index],
                                      role: tree.nodes[row.index].role, box: box, refused: refused, check: check)
    }

    /// Never send a coordinate click to a recycling list. Re-aim only before Press, never after it,
    /// even if the app times out answering the action.
    @MainActor
    static func pressLiveRow<World: PressWorld>(_ query: String, world: World, list: World.Element,
                                                scene: World.Scene, first: World.Element, role: String, box: CGRect,
                                                refused: NSRegularExpression? = nil,
                                                check: ((CGRect) async throws -> () throws -> Void)? = nil) async throws -> PressOutcome {
        var element = first
        var shown = box
        let deadline = ContinuousClock.now + .milliseconds(1500)
        for attempt in 0..<8 {
            // While rows change places, their list may be half drawn: look again a moment later, not for long.
            if attempt > 2 {
                guard ContinuousClock.now < deadline else { break }
                try await Task.sleep(for: .milliseconds(60))
            }
            guard await world.pictured(), world.shows(shown), world.scene() == scene, world.blocked() == nil else { break }
            let sure: (() throws -> Void)?
            do { sure = try await check?(shown) } catch PressDecline.changed { continue }
            let (now, elements) = world.read(again: list, query)
            guard let row = now.liveRow(query, refused: refused), now.nodes[row.index].role == role, let frame = now.nodes[row.index].shown else { continue }
            let found = elements[row.index]
            if shown != frame || !world.same(found, element) {
                element = found
                shown = frame
                continue
            }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            try world.checkFront(cellValue: true)
            try sure?()
            guard world.scene() == scene, let hit = world.hit(at: point).first, world.same(hit, element),
                  world.takesPress(hit) else { continue }
            let final = world.read(again: hit, query).tree
            guard final.complete, final.nodes.count == 1, final.nodes[0].liveTitle(query, refused: refused),
                  final.nodes[0].role == role, final.nodes[0].frame == frame else { continue }
            world.show(at: point)
            let answer = world.press(hit)
            return .pressed(remark: answer == .sent ? nil : VNCBatchReport.nothingChanged)
        }
        throw VNCTransportError("what is under the pointer changed; nothing was clicked")
    }
}
