// Keeps the screen saver (and the lock that follows it) away while a benchmark runs.
//
// The screen saver counts time since the last keyboard or mouse event. caffeinate keeps the display
// on but does not reset that count, and accessibility actions do not either. So every 30 seconds
// this posts a mouse move to where the cursor already is: the idle count resets and nothing moves.
// It exits when the process it watches (the benchmark) exits. It cannot unlock a locked screen.
//
// Usage: awake <pid>
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let watched = Int32(CommandLine.arguments[1]) else {
    FileHandle.standardError.write("usage: awake <pid>\n".data(using: .utf8)!)
    exit(1)
}
while kill(watched, 0) == 0 {
    let here = CGEvent(source: nil)?.location ?? .zero
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: here, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    sleep(30)
}
