import AppKit
import VNCCore

/// click "Edit" for "Rose": which of several alike, by the words of its own card. It becomes the place's number, so every
/// check of a click by number follows, and right before the button that place must still be the one that belongs there.
@MainActor
extension ThisMac {
    static var partner: (query: String, near: String)?

    private static func partnerBox(of query: String, near: String) -> CGRect? {
        limitAccessibility(to: 0.25)
        defer { limitAccessibility(to: nil) }
        let app = AXUIElementCreateApplication(expected)
        wake(app)
        guard let window = element(attribute(app, kAXFocusedWindowAttribute)) else { return nil }
        let screens = MacCursor.displays.reduce(CGRect.null) { $0.union($1) }
        let tree = NamedElements.walk([window], display: screens, query: query, budget: 2, visibleFirst: true).tree
        return tree.partner(of: query, near: near).flatMap { tree.nodes[$0].shown?.insetBy(dx: -4, dy: -4) }
    }

    static func partnerNumber(of query: String, near: String, step: VNCBatchStep, first: Int) async throws -> Int? {
        try checkFront()
        let lines = try await read(try await capture())
        let places = VNCSays.places(query: query, in: lines)
        if let box = partnerBox(of: query, near: near) {
            let found = places.indices.filter {
                box.contains(CGPoint(x: origin.x + Double(places[$0].centerX) / scale, y: origin.y + Double(places[$0].centerY) / scale))
            }
            if found.count == 1 { return found[0] + 1 }
        }
        unfound = true
        let words = VNCBatchReport.quotedText(query)
        print(VNCBatchReport.stepLine(number: first, step: step, state: nil, stopped: true,
            reason: places.isEmpty ? "STOPPED: could not read \(words) on the screen"
                : "STOPPED: not sure which \(words) belongs to \(VNCBatchReport.quotedText(near)). Pick its number from this list, by what is close to it"))
        VNCSays.surroundings(of: places, in: lines).forEach { print($0) }
        return nil
    }

    /// The page may have moved between the count and the click.
    static func checkPartner(at point: CGPoint) throws {
        guard let partner else { return }
        guard let box = partnerBox(of: partner.query, near: partner.near), box.contains(point) else { throw changed }
    }
}
