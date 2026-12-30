import Foundation

extension NamedNode {
    public func liveTitle(_ query: String, refused: NSRegularExpression?) -> Bool {
        let labels = FocusGuard.nonBlank(names)
        return (role == "AXGenericElement" || (role == "AXStaticText" && scrollsByPage))
            && enabled && presses && !hidden && !labels.isEmpty
            && labels.allSatisfy { VNCSays.normalize($0) == VNCSays.normalize(query) }
            && LookOnce.harmless(labels + [value, help, query], address: nil, refused: refused)
    }
}

extension DirectPress {
    /// Never send a coordinate click to a recycling list. Re-aim only before Press, never after it,
    /// even if the app times out answering the action.
    @MainActor
    static func pressLiveRow<World: PressWorld>(_ query: String, world: World, list: World.Element,
                                                scene: World.Scene, first: World.Element, role: String, box: CGRect) async throws -> PressOutcome {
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
            let (now, elements) = world.read(again: list, query)
            guard let row = now.liveRow(query), now.nodes[row.index].role == role, let frame = now.nodes[row.index].shown else { continue }
            let found = elements[row.index]
            if shown != frame || !world.same(found, element) {
                element = found
                shown = frame
                continue
            }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            try world.checkFront(cellValue: true)
            guard world.scene() == scene, let hit = world.hit(at: point).first, world.same(hit, element),
                  world.takesPress(hit) else { continue }
            let final = world.read(again: hit, query).tree
            guard final.complete, final.nodes.count == 1, final.nodes[0].liveTitle(query, refused: nil),
                  final.nodes[0].role == role, final.nodes[0].frame == frame else { continue }
            world.show(at: point)
            let answer = world.press(hit)
            return .pressed(remark: answer == .sent ? nil : VNCBatchReport.nothingChanged)
        }
        throw VNCTransportError("what is under the pointer changed; nothing was clicked")
    }
}
