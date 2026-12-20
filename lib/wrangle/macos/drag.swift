// Screen points, top-left origin. Only Safari may receive the initial mouse-down.
import AppKit

func safariAt(_ point: CGPoint) -> Bool {
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return false }
    for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point) else { continue }
        guard let pid = window[kCGWindowOwnerPID as String] as? pid_t else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Safari"
    }
    return false
}

func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

func drag(from start: CGPoint, to end: CGPoint) -> Bool {
    guard let original = CGEvent(source: nil)?.location, safariAt(start) else { return false }
    defer { CGWarpMouseCursorPosition(original) }
    post(.mouseMoved, start)
    usleep(30_000)
    guard safariAt(start) else { return false }
    post(.leftMouseDown, start)
    for step in 1...30 {
        usleep(16_667)
        let t = CGFloat(step) / 30
        post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t,
                                        y: start.y + (end.y - start.y) * t))
    }
    post(.leftMouseUp, end)
    return true
}

let args = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard args.count == 4, drag(from: CGPoint(x: args[0], y: args[1]), to: CGPoint(x: args[2], y: args[3])) else {
    FileHandle.standardError.write(Data("Something else is over the frame\n".utf8))
    exit(1)
}
