import AppKit

@MainActor
enum PointerMove {
    /// Quartz coordinates, including y == 0 on the main display. No return trip: the
    /// cursor has to remain on the very edge for an auto-hidden menu bar to open.
    static func move(to place: String, in app: NSRunningApplication) async throws {
        guard let start = CGEvent(source: nil)?.location else { throw Problem("Cannot locate the pointer.") }
        var display = CGMainDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(start, 1, &display, &count) == .success, count == 1 else {
            throw Problem("Cannot locate the display.")
        }
        let frame = CGDisplayBounds(display)
        var end = CGPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
        if place.contains("left") { end.x = frame.minX }
        if place.contains("right") || place == "corner" { end.x = frame.maxX - 1 }
        if place.contains("top") || place == "menu bar" || place == "corner" { end.y = frame.minY }
        if place.contains("bottom") { end.y = frame.maxY - 1 }
        var expected = start
        for i in 1...24 {
            try Task.checkCancellation()
            if let now = CGEvent(source: nil)?.location,
               abs(now.x - expected.x) > 8 || abs(now.y - expected.y) > 8 {
                // A posted event can arrive a moment late. One more look tells that
                // apart from a person moving the pointer.
                try await Task.sleep(for: .milliseconds(20))
                if let later = CGEvent(source: nil)?.location,
                   abs(later.x - expected.x) > 8 || abs(later.y - expected.y) > 8 {
                    throw Problem("Stopped moving the pointer.")
                }
            }
            guard app.isActive, NSEvent.pressedMouseButtons == 0 else {
                throw Problem("Stopped moving the pointer.")
            }
            let t = CGFloat(i) / 24
            let fraction = t * t * (3 - 2 * t)
            let next = CGPoint(x: (start.x + (end.x - start.x) * fraction).rounded(),
                               y: (start.y + (end.y - start.y) * fraction).rounded())
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: next, mouseButton: .left) else {
                throw Problem("Cannot move the pointer.")
            }
            event.post(tap: .cghidEventTap)
            expected = next
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
