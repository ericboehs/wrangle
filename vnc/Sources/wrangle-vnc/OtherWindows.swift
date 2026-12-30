import AppKit
import ApplicationServices
import VNCCore

extension ThisMac {
    /// Only Voice supplies this list, after excluding protected apps. Never photograph another window.
    static var otherApps: Set<pid_t>? {
        ProcessInfo.processInfo.environment["WRANGLE_VOICE_WINDOWS"].map { Set($0.split(separator: ",").compactMap { pid_t($0) }) }
    }

    static func verifyWindow(_ target: String, query: String) throws {
        let app = AXUIElementCreateApplication(expected)
        guard let front = windows().first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == expected && $0[kCGWindowLayer as String] as? Int == 0 }),
              let number = front[kCGWindowNumber as String] as? Int, target == "\(expected):\(number)",
              let window = NamedElements.element(NamedElements.copy(app, kAXFocusedWindowAttribute)),
              let box = frame(of: window), box == bounds(of: front),
              NamedElements.copy(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole else {
            throw VNCTransportError("The requested window changed. Nothing was clicked.")
        }
        let tree = NamedElements.walk([window], display: box, query: query, budget: 0.45).tree
        guard tree.visibleControls(query, sound: NamedElements.bySound).count == 1,
              !tree.nodes.contains(where: { $0.modal || $0.role == "AXSheet" }) else {
            throw VNCTransportError("The requested control changed. Nothing was clicked.")
        }
    }

    /// No focus change until the front window has answered twice, on either side of the search.
    static func tryOtherWindows(_ query: String, browser: Bool, allowed: Set<pid_t>) async throws -> Bool {
        guard !allowed.isEmpty, let cursor = MacCursor.place, !MacCursor.pressed,
              let window = NamedElements.element(NamedElements.copy(AXUIElementCreateApplication(expected), kAXFocusedWindowAttribute)),
              let box = frame(of: window), !box.isEmpty else { return false }
        func clear() -> Bool {
            guard !MacCursor.pressed, MacCursor.place == cursor, frontmost() == expected,
                  SystemDialogs.find(front: expected) == nil, !SystemDialogs.passwordPrompt(front: expected), !passwordFocused(),
                  menuWindows().isEmpty, let now = NamedElements.element(NamedElements.copy(AXUIElementCreateApplication(expected), kAXFocusedWindowAttribute)),
                  CFEqual(now, window), frame(of: now) == box, NamedElements.copy(now, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole else { return false }
            let read = NamedElements.walk([now], display: box, query: query, budget: 0.25)
            return read.tree.clearMiss(query, browser: browser, loaded: { NamedElements.copy(read.elements[$0], "AXLoaded") as? Bool == true })
        }
        guard clear() else { return false }
        return try await bringForward(query, allowed: allowed, sound: false, recheck: clear)
    }

    static func bringForward(_ query: String, allowed: Set<pid_t>, sound: Bool, recheck: (() -> Bool)? = nil) async throws -> Bool {
        let stack = windows()
        let tracing = ProcessInfo.processInfo.environment["WRANGLE_CLICK_TRACE"] == "1"
        var checked = 0, candidates = 0, incomplete = false
        defer {
            if tracing { print("way: other windows checked \(checked), candidates \(candidates), incomplete \(incomplete)") }
        }
        let deadline = Date().addingTimeInterval(0.55)
        var matches: [(NSRunningApplication, AXUIElement, CGRect, CGPoint, Int)] = []
        limitAccessibility(to: 0.05)
        defer { limitAccessibility(to: nil) }
        for (offset, entry) in stack.enumerated() {
            guard entry[kCGWindowLayer as String] as? Int == 0, let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != expected, allowed.contains(pid), let number = entry[kCGWindowNumber as String] as? Int,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular, !app.isHidden else { continue }
            let box = bounds(of: entry)
            guard !box.isEmpty, !stack.prefix(offset).contains(where: { $0[kCGWindowLayer as String] as? Int == 0 && bounds(of: $0).contains(box) }) else { continue }
            guard Date() < deadline else { return false }
            let root = AXUIElementCreateApplication(pid)
            guard let list = NamedElements.copy(root, kAXWindowsAttribute) as? [AXUIElement],
                  let window = list.first(where: { frame(of: $0) == box }),
                  NamedElements.copy(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  NamedElements.copy(window, kAXMinimizedAttribute) as? Bool == false,
                  NamedElements.copy(window, kAXModalAttribute) as? Bool != true else { continue }
            let read = NamedElements.walk([window], display: box, query: query, budget: deadline.timeIntervalSinceNow)
            checked += 1
            guard read.tree.complete, Date() < deadline else { incomplete = true; return false }
            guard !read.tree.nodes.contains(where: { $0.modal || $0.role == "AXSheet" }) else { continue }
            if recheck != nil, read.tree.awaitsPage || !read.tree.pageDialogs.isEmpty { return false }
            for index in read.tree.visibleControls(query, sound: sound) {
                candidates += 1
                guard let rect = read.tree.nodes[index].shown else { continue }
                let point = CGPoint(x: rect.midX, y: rect.midY)
                // Transparent overlays can cover the display without taking clicks. Ask accessibility
                // which control would actually receive the hit, including for same-sized windows.
                guard MacCursor.displays.contains(where: { $0.contains(point) }),
                      let hit = hitElement(at: point), let owner = read.tree.control(of: index),
                      CFEqual(hit, read.elements[owner]) || ancestors(of: hit)?.contains(where: { CFEqual($0, read.elements[owner]) }) == true
                else { continue }
                if recheck != nil {
                    guard read.tree.nodes[index].names.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }),
                          LookOnce.harmless(read.tree.texts(of: owner), address: nil, refused: nil) else { return false }
                }
                matches.append((app, window, box, point, number))
            }
        }
        guard let (app, window, box, point, number) = matches.first else { return false }
        if let recheck {
            guard matches.count == 1, candidates == 1, recheck() else { return false }
            try checkSiteBeforeInput()
            try checkFront()
        }
        guard matches.count == 1 else {
            let names = Set(matches.compactMap { $0.0.localizedName }).sorted().joined(separator: ", ")
            throw VNCTransportError("More than one match in \(names). Bring the intended window forward first.")
        }
        let pid = app.processIdentifier
        guard frontmost() == expected,
              topBounds(at: point, of: pid) == box else { throw VNCTransportError("The front window changed. Nothing was clicked.") }
        _ = app.activate(options: [])
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        for _ in 0..<20 {
            if frontmost() == pid, let focused = NamedElements.element(NamedElements.copy(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)),
               CFEqual(focused, window), frame(of: window) == box {
                print("voice-window \(pid):\(number)")
                return true
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw VNCTransportError("The requested window did not come forward. Nothing was clicked.")
    }
}
