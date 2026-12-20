// Glides the visible pointer to a screen point so a person watching can follow what Wrangle is
// about to act on. Purely visual: CGWarpMouseCursorPosition moves the cursor without posting any
// mouse event, so nothing hovers, clicks or scrolls. The point always comes from an observed ref's
// frame, never from a model.
//
//   pointer X Y [MILLISECONDS]
import CoreGraphics
import Foundation

func glide(to target: CGPoint, milliseconds: Double) {
    let start = CGEvent(source: nil)?.location ?? target
    // Time-based: a slow warp drops frames instead of stretching the glide.
    let begin = ProcessInfo.processInfo.systemUptime
    let total = milliseconds / 1000
    while true {
        let t = min((ProcessInfo.processInfo.systemUptime - begin) / max(total, 0.001), 1)
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        CGWarpMouseCursorPosition(CGPoint(x: start.x + (target.x - start.x) * eased,
                                          y: start.y + (target.y - start.y) * eased))
        if t >= 1 { break }
        usleep(16_000)
    }
    // A warp leaves the cursor detached from the mouse for a moment; reattach so a person's own
    // mouse keeps working at once.
    CGAssociateMouseAndMouseCursorPosition(1)
}

let args = CommandLine.arguments.dropFirst().compactMap(Double.init)
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: pointer X Y [MILLISECONDS]\n".data(using: .utf8)!)
    exit(2)
}
glide(to: CGPoint(x: args[0], y: args[1]), milliseconds: args.count > 2 ? min(max(args[2], 0), 2000) : 350)
