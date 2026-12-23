import Cocoa
import ApplicationServices
import CoreGraphics
import Darwin

let protocolVersion = "1.2"
let maxSnapshotNodes = 1_500
let maxChildrenPerNode = 120
let maxTextCharacters = 500
// A list longer than this is read by the rows on screen; "look closer" (a drill) reads further.
let maxUnscrolledRows = 40
let maxSnapshotSeconds = 15.0

enum HelperFailure: Error {
    case refused(String, String, String?, [String: Any]?)
}

// LaunchServices leaves launchDate unset for directly executed app bundles such as `tart run`.
// Kernel process birth time remains available there and still detects PID reuse across app restarts.
func processInstance(_ app: NSRunningApplication) throws -> String {
    let pid = app.processIdentifier
    var info = proc_bsdinfo()
    let expected = MemoryLayout<proc_bsdinfo>.size
    let actual = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(expected))
    guard actual == expected, info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1_000_000 else {
        throw HelperFailure.refused("scope_changed", "The application has no stable launch identity", nil, nil)
    }
    return "macos-proc-v2:\(pid):\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
}

func application(_ pid: pid_t, expected: String?) throws -> NSRunningApplication {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
        throw HelperFailure.refused("scope_changed", "The scoped application is no longer running", nil, nil)
    }
    let actual = try processInstance(app)
    if let expected, expected != actual {
        throw HelperFailure.refused("scope_changed", "The scoped application process was replaced", nil,
                                    ["expected": expected, "actual": actual])
    }
    return app
}

func runningApplications(named wanted: String) -> [NSRunningApplication] {
    let needle = wanted.lowercased()
    return NSWorkspace.shared.runningApplications.filter { app in
        guard !app.isTerminated else { return false }
        return app.bundleIdentifier?.lowercased() == needle || app.localizedName?.lowercased() == needle
    }
}

func rect(_ dictionary: [String: Any]) -> [String: Double]? {
    guard let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return nil }
    return ["x": bounds.origin.x, "y": bounds.origin.y,
            "width": bounds.size.width, "height": bounds.size.height]
}

func windows(appName: String, titles: Bool) throws -> [[String: Any]] {
    let apps = runningApplications(named: appName)
    guard !apps.isEmpty else {
        throw HelperFailure.refused("app_not_found", "Application is not running", "Open \(appName) and try again", nil)
    }
    let byPID = Dictionary(uniqueKeysWithValues: try apps.map {
        (Int($0.processIdentifier), (try processInstance($0), $0.bundleIdentifier ?? ""))
    })
    let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    var firstForPID = Set<Int>()
    return records.compactMap { record in
        guard let pid = record[kCGWindowOwnerPID as String] as? Int,
              let identity = byPID[pid],
              (record[kCGWindowLayer as String] as? Int) == 0,
              let number = record[kCGWindowNumber as String] as? Int,
              let rawBounds = record[kCGWindowBounds as String] as? [String: Any],
              let bounds = rect(rawBounds), bounds["width", default: 0] > 1, bounds["height", default: 0] > 1
        else { return nil }
        let focused = pid_t(pid) == frontPID && !firstForPID.contains(pid)
        firstForPID.insert(pid)
        var result: [String: Any] = [
            "id": "w-\(number)", "number": number, "pid": pid, "process_instance": identity.0,
            "bundle_id": identity.1, "app_name": record[kCGWindowOwnerName as String] as? String ?? appName,
            "bounds": bounds, "focused": focused,
            "visible": (record[kCGWindowIsOnscreen as String] as? Bool) ?? true
        ]
        if titles, let title = record[kCGWindowName as String] as? String { result["title"] = title }
        return result
    }
}

func displays() -> [[String: Any]] {
    guard let primary = NSScreen.screens.first else { return [] }
    let top = primary.frame.maxY
    return NSScreen.screens.enumerated().map { index, screen in
        let frame = screen.frame
        let visible = screen.visibleFrame
        let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        return [
            "id": "display-\(number)", "index": index, "primary": index == 0,
            "scale": screen.backingScaleFactor,
            "bounds": ["x": frame.minX, "y": top - frame.maxY,
                       "width": frame.width, "height": frame.height],
            "visible_bounds": ["x": visible.minX, "y": top - visible.maxY,
                               "width": visible.width, "height": visible.height]
        ]
    }
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func boolean(_ element: AXUIElement, _ name: String) -> Bool? {
    attribute(element, name) as? Bool
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

func point(_ value: CFTypeRef?) -> CGPoint? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var result = CGPoint.zero
    return AXValueGetValue(value as! AXValue, .cgPoint, &result) ? result : nil
}

func size(_ value: CFTypeRef?) -> CGSize? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var result = CGSize.zero
    return AXValueGetValue(value as! AXValue, .cgSize, &result) ? result : nil
}

// A watcher's pointer glides to the control before the action unless disabled: the
// overlay's own pointer, or the real cursor warped with WRANGLE_POINTER_WARP=1. Visual only: no
// mouse event is posted, and the point is the target's own frame.
func showPointer(at bounds: CGRect?) {
    guard ProcessInfo.processInfo.environment["WRANGLE_SHOW_POINTER"] != "0", let bounds,
          bounds.width > 0, bounds.height > 0 else { return }
    let milliseconds = min(max(Double(ProcessInfo.processInfo.environment["WRANGLE_POINTER_MS"] ?? "") ?? 350, 0), 2000)
    let target = CGPoint(x: bounds.midX, y: bounds.midY)
    // The overlay's own pointer, so the user's cursor never moves; WRANGLE_POINTER_WARP=1 warps it.
    if ProcessInfo.processInfo.environment["WRANGLE_POINTER_WARP"] != "1" {
        overlaySignal("move \(Int(target.x.rounded())) \(Int(target.y.rounded())) \(Int(milliseconds))")
        if ProcessInfo.processInfo.environment["WRANGLE_POINTER_WAIT"] == "1" {
            usleep(useconds_t(milliseconds * 1000))
        }
        return
    }
    let start = CGEvent(source: nil)?.location ?? target
    // Time-based: a warp can be slow (tens of ms in a VM), so frames are dropped rather than the
    // glide stretched; it always ends on time and on the target.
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
    CGAssociateMouseAndMouseCursorPosition(1)
}

func elementBounds(_ element: AXUIElement) -> CGRect? {
    guard let origin = point(attribute(element, kAXPositionAttribute)),
          let dimensions = size(attribute(element, kAXSizeAttribute)),
          dimensions.width >= 0, dimensions.height >= 0 else { return nil }
    return CGRect(origin: origin, size: dimensions)
}

func boundsDictionary(_ bounds: CGRect) -> [String: Double] {
    ["x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height]
}

func inputBounds(_ value: Any?) -> CGRect? {
    guard let dictionary = value as? [String: Any],
          let x = dictionary["x"] as? NSNumber, let y = dictionary["y"] as? NSNumber,
          let width = dictionary["width"] as? NSNumber, let height = dictionary["height"] as? NSNumber
    else { return nil }
    return CGRect(x: x.doubleValue, y: y.doubleValue, width: width.doubleValue, height: height.doubleValue)
}

func nearlyEqual(_ first: CGRect, _ second: CGRect, tolerance: Double = 2) -> Bool {
    abs(first.minX - second.minX) <= tolerance && abs(first.minY - second.minY) <= tolerance &&
        abs(first.width - second.width) <= tolerance && abs(first.height - second.height) <= tolerance
}

func overlapScore(_ first: CGRect, _ second: CGRect) -> Double {
    let overlap = first.intersection(second)
    guard !overlap.isNull else { return 0 }
    let smaller = min(first.width * first.height, second.width * second.height)
    return smaller > 0 ? (overlap.width * overlap.height) / smaller : 0
}

func windowNumber(_ identifier: String) -> CGWindowID? {
    guard identifier.hasPrefix("w-"), let number = UInt32(identifier.dropFirst(2)), number > 0 else { return nil }
    return CGWindowID(number)
}

func verifyCGWindow(pid: pid_t, identifier: String, expectedBounds: CGRect) throws -> CGRect {
    guard let number = windowNumber(identifier) else {
        throw HelperFailure.refused("bad_request", "Invalid scoped window identifier", nil, nil)
    }
    let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]] ?? []
    guard let record = records.first(where: {
        ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number
    }), (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
          let rawBounds = record[kCGWindowBounds as String] as? [String: Any],
          let currentBounds = rect(rawBounds).flatMap({ inputBounds($0) }),
          nearlyEqual(currentBounds, expectedBounds)
    else {
        throw HelperFailure.refused("scope_changed", "The exact CoreGraphics window changed before AX access", nil,
                                    ["window_id": identifier])
    }
    return currentBounds
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

// Which children of a long list to read, on-screen rows first. Many lists (Mail's messages) build a
// row only when it is asked for, so reading those scrolled away costs tens of times more per row.
// `visible` holds child indexes, `rows` how many of the children are rows: what follows them (column
// headers) is kept. Asked for the list itself (`closer`), the rows from the top fill up the limit.
func childIndexes(total: Int, rows: Int, visible: [Int]?, closer: Bool, limit: Int, unscrolled: Int) -> [Int] {
    let first = Array(0..<min(total, limit))
    guard total > unscrolled, let visible else { return first }
    let shown = visible.filter { $0 >= 0 && $0 < total }.sorted()
    let rest = Array(min(max(rows, 0), total)..<total).prefix(12)
    var seen = Set<Int>()
    return Array((shown + rest + (closer ? first : [])).filter { seen.insert($0).inserted }.prefix(limit))
}
// end childIndexes

func children(_ element: AXUIElement, from start: Int, count: Int) -> [AXUIElement]? {
    var values: CFArray?
    guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, start, count, &values) == .success
    else { return nil }
    return values as? [AXUIElement]
}

func attributeCount(_ element: AXUIElement, _ name: String) -> Int? {
    var count: CFIndex = 0
    return AXUIElementGetAttributeValueCount(element, name as CFString, &count) == .success ? count : nil
}

// The child indexes of the rows on screen, or nil when the element does not say which those are.
// A row's own AXIndex is used only when the child there is that very row.
func visibleChildIndexes(_ element: AXUIElement) -> [Int]? {
    for name in [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] {
        guard let visible = attribute(element, name) as? [AXUIElement], !visible.isEmpty else { continue }
        var all: [AXUIElement]?
        return visible.prefix(maxChildrenPerNode).compactMap { row in
            if let index = attribute(row, kAXIndexAttribute) as? Int, index >= 0,
               let child = children(element, from: index, count: 1)?.first, CFEqual(child, row) { return index }
            if all == nil { all = axChildren(element) }
            return all?.firstIndex { CFEqual($0, row) }
        }
    }
    return nil
}

// The children to read with their indexes, and how many there are. An element that failed to answer
// is not one without children: `total` is then at least 1, so the snapshot says something is missing.
func listedChildren(_ element: AXUIElement, closer: Bool) -> (listed: [(Int, AXUIElement)], total: Int) {
    if let total = attributeCount(element, kAXChildrenAttribute), total > maxUnscrolledRows {
        let indexes = childIndexes(total: total, rows: attributeCount(element, kAXRowsAttribute) ?? total,
                                   visible: visibleChildIndexes(element), closer: closer,
                                   limit: maxChildrenPerNode, unscrolled: maxUnscrolledRows)
        if let all = children(element, from: 0, count: total) {
            return (indexes.filter { $0 < all.count }.map { ($0, all[$0]) }, max(total, all.count))
        }
        return ([], total)
    }
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
    let all = value as? [AXUIElement] ?? []
    return (Array(all.enumerated().prefix(maxChildrenPerNode)).map { ($0.offset, $0.element) },
            result == .cannotComplete ? 1 : all.count)
}

func sessionLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return (session?["CGSSessionScreenIsLocked"] as? Bool) == true
}

func exactAXWindow(pid: pid_t, identifier: String, expectedBounds: CGRect) throws -> AXUIElement {
    if sessionLocked() {
        throw HelperFailure.refused("session_locked", "The macOS session is locked", "Unlock it and observe again", nil)
    }
    let currentBounds = try verifyCGWindow(pid: pid, identifier: identifier, expectedBounds: expectedBounds)
    let applicationElement = AXUIElementCreateApplication(pid)
    let candidates = axChildren(applicationElement).filter {
        string($0, kAXRoleAttribute) == kAXWindowRole && elementBounds($0).map {
            overlapScore($0, currentBounds) >= 0.90 &&
                abs($0.midX - currentBounds.midX) <= 32 && abs($0.midY - currentBounds.midY) <= 32
        } == true
    }
    guard candidates.count == 1, let match = candidates.first else {
        throw HelperFailure.refused(
            candidates.isEmpty ? "action_not_supported" : "ambiguous_target",
            candidates.isEmpty ? "No AX window matched the exact CoreGraphics root" :
                "More than one AX window matched the exact CoreGraphics root",
            nil, ["window_id": identifier, "candidate_count": candidates.count]
        )
    }
    return match
}

func normalizedRole(_ raw: String?) -> String {
    guard var role = raw, !role.isEmpty else { return "unknown" }
    if role.hasPrefix("AX") { role.removeFirst(2) }
    return role.lowercased().replacingOccurrences(of: "_", with: "")
}

func normalizedSubrole(_ raw: String?) -> String? {
    guard var role = raw, !role.isEmpty else { return nil }
    if role.hasPrefix("AX") { role.removeFirst(2) }
    return role.lowercased().replacingOccurrences(of: "_", with: "")
}

func directElementName(_ element: AXUIElement, role: String, help: Bool = true) -> String {
    for name in help ? [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXLabel"]
                     : [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel"] {
        if let value = string(element, name), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(value.prefix(maxTextCharacters))
        }
    }
    if role == "statictext", let value = string(element, kAXValueAttribute) {
        return String(value.prefix(maxTextCharacters))
    }
    return ""
}

func elementName(_ element: AXUIElement, role: String) -> String {
    guard ["row", "treeitem", "cell"].contains(role) else { return directElementName(element, role: role) }
    // A row is named by its own label, else by the text inside it. Help text ("Perform press…
    // to open note") says how to use a row, not which one it is, so it is the last resort.
    let own = directElementName(element, role: role, help: false)
    if !own.isEmpty { return own }
    var queue = axChildren(element).map { ($0, 1) }
    var visited = 0
    while !queue.isEmpty && visited < 24 {
        let (child, depth) = queue.removeFirst()
        visited += 1
        let childRole = normalizedRole(string(child, kAXRoleAttribute))
        let name = directElementName(child, role: childRole, help: false)
        if !name.isEmpty { return name }
        if depth < 2 { queue.append(contentsOf: axChildren(child).map { ($0, depth + 1) }) }
    }
    let contents = deepRowName(element)
    return contents.isEmpty ? directElementName(element, role: role) : contents
}

// Some lists put a row's text deeper than the shallow search above: a Notes note is
// row > cell > row > text. Read a few levels further and join the first distinct texts
// (in Notes: preview, time, folder, title), so rows with the same title still read differently.
func deepRowName(_ element: AXUIElement) -> String {
    var queue = axChildren(element).map { ($0, 1) }
    var visited = 0
    var parts: [String] = []
    while !queue.isEmpty && visited < 48 && parts.count < 4 {
        let (child, depth) = queue.removeFirst()
        visited += 1
        let childRole = normalizedRole(string(child, kAXRoleAttribute))
        // Text only: an icon's description ("move", "pinned") is not part of what the row says.
        let name = childRole == "image" ? "" :
            directElementName(child, role: childRole, help: false).trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !parts.contains(name) && !name.hasPrefix("_NS:") { parts.append(name) }
        if depth < 4 { queue.append(contentsOf: axChildren(child).map { ($0, depth + 1) }) }
    }
    return parts.joined(separator: " · ")
}

func scalarValue(_ element: AXUIElement, secure: Bool) -> Any? {
    guard !secure, let value = attribute(element, kAXValueAttribute) else { return nil }
    if let text = value as? String { return String(text.prefix(maxTextCharacters)) }
    if let flag = value as? Bool { return flag }
    if let number = value as? NSNumber { return number }
    return nil
}

func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
}

func actionNames(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
    return names as? [String] ?? []
}

func operationMap(_ element: AXUIElement, role: String, subrole: String?) -> [String: String] {
    if boolean(element, kAXEnabledAttribute) == false ||
        ["closebutton", "minimizebutton", "zoombutton", "fullscreenbutton"].contains(subrole ?? "") {
        return [:]
    }
    let names = actionNames(element)
    var operations: [String: String] = [:]
    let textRole = ["textfield", "textarea", "searchfield", "combobox"].contains(role)
    if textRole && isSettable(element, kAXValueAttribute) {
        operations["SET_TEXT"] = "AXSetValue"
        operations["CLEAR"] = "AXSetValue"
    }
    if clickMode && textRole && isAppFocused(element) {
        // A focused field editor (Finder's rename box) draws a value set through accessibility but
        // commits only what was typed, so click mode types: select all, then the exact text.
        operations["SET_TEXT"] = "type"
        operations["CLEAR"] = "type"
    }
    if clickMode {
        // Click mode names what a press would really do and adds the pointer and keyboard steps that
        // accessibility alone cannot express, like selecting a Finder icon whose only action opens it.
        if names.contains("AXOpen") && !names.contains(kAXPressAction) {
            operations["OPEN"] = "AXOpen"
            if boolean(element, kAXSelectedAttribute) != true { operations["SELECT"] = "click" }
        }
        if keyTarget(element) {
            operations["KEY_RETURN"] = "key:36"
            operations["KEY_ESCAPE"] = "key:53"
        }
    }
    if operations["OPEN"] != nil {
        // Already named above; the press branches below would call the same AXOpen PRESS.
    } else if ["checkbox", "switch", "radiobutton"].contains(role), names.contains(kAXPressAction) {
        operations["TOGGLE"] = kAXPressAction
    } else if ["row", "treeitem", "cell"].contains(role),
              isSettable(element, kAXSelectedAttribute), boolean(element, kAXSelectedAttribute) != true {
        operations["PRESS"] = "AXSetSelected"
    } else if let action = [kAXPressAction, "AXOpen", "AXConfirm"].first(where: names.contains) {
        operations["PRESS"] = action
    }
    if isSettable(element, kAXExpandedAttribute), let expanded = boolean(element, kAXExpandedAttribute) {
        operations[expanded ? "COLLAPSE" : "EXPAND"] = "AXSetExpanded"
    }
    return operations
}

let clickMode = ProcessInfo.processInfo.environment["WRANGLE_CLICK"] == "1"

// Keys go where the keyboard is: the app's focused element, or a selected item inside it (a
// selected Finder icon in its focused list). Selected cells elsewhere (a sidebar) get no keys.
// An element's own AXFocused is not trusted: Finder's sidebar cells all report it.
func keyTarget(_ element: AXUIElement) -> Bool {
    guard let focused = appFocusedElement(element) else { return false }
    if CFEqual(element, focused) { return true }
    return boolean(element, kAXSelectedAttribute) == true && within(element, focused)
}

func isAppFocused(_ element: AXUIElement) -> Bool {
    appFocusedElement(element).map { CFEqual(element, $0) } ?? false
}

func appFocusedElement(_ element: AXUIElement) -> AXUIElement? {
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success,
          let raw = attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
          CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    return (raw as! AXUIElement)
}

// Tells the watcher's overlay (macos/overlay.swift) to draw a ripple or a key caption. Never blocks:
// with no overlay reading the FIFO, the open fails and the event is dropped.
func overlaySignal(_ line: String) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["WRANGLE_SHOW_POINTER"] != "0" else { return }
    let path = environment["WRANGLE_OVERLAY_FIFO"] ??
        FileManager.default.temporaryDirectory.appendingPathComponent("wrangle-overlay.fifo").path
    let descriptor = open(path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
          info.st_mode & S_IFMT == S_IFIFO else { return }
    let data = Array((line.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)
    _ = data.withUnsafeBufferPointer { write(descriptor, $0.baseAddress, $0.count) }
}

// The overlay caption for typed text: the text (first 80 characters), or only its length when the
// field is a secure text field or is named like a password. The FIFO is private to this user.
func typedCaption(_ value: String, element: AXUIElement) -> String {
    let role = normalizedRole(string(element, kAXRoleAttribute))
    let subrole = normalizedSubrole(string(element, kAXSubroleAttribute))
    let name = elementName(element, role: role)
    let secure = subrole == "securetextfield" ||
        name.range(of: "password|passcode|security code", options: [.regularExpression, .caseInsensitive]) != nil
    // The overlay reads one command per line, so a line break in typed text must never reach it.
    let flat = String(value.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : Character($0) })
    return secure ? "typed \(value.count) chars" : "⌨ " + String(flat.prefix(80))
}

// An action happens where the user can see it: the window is raised above its app's others and the
// app brought in front of the rest, each only when needed (WRANGLE_RAISE=0 leaves both alone). A
// courtesy: it never fails the action.
func bringForward(_ window: AXUIElement, pid: pid_t) {
    guard ProcessInfo.processInfo.environment["WRANGLE_RAISE"] != "0" else { return }
    var main: CFTypeRef?
    let isMain = AXUIElementCopyAttributeValue(window, kAXMainAttribute as CFString, &main) == .success &&
        (main as? Bool) == true
    if !isMain {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    // Through Accessibility rather than NSRunningApplication.activate(), which macOS ignores when a
    // background process asks (cooperative activation).
    if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString,
                                     kCFBooleanTrue)
        usleep(150_000)
    }
}

func overlayClick(_ bounds: CGRect?) {
    guard let bounds, bounds.width > 0 else { return }
    overlaySignal("click \(Int(bounds.midX)) \(Int(bounds.midY))")
}

// A real click at the centre of the target's own frame, only if a hit-test at that point reaches the
// target (or something inside it): a click must never land on whatever happens to be drawn on top.
func realClick(_ element: AXUIElement, pid: pid_t) throws {
    guard let bounds = elementBounds(element), bounds.width > 0, bounds.height > 0 else {
        throw HelperFailure.refused("action_not_supported", "Target has no frame to click", nil, nil)
    }
    if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
        app.activate()
        usleep(150_000)
    }
    let point = CGPoint(x: bounds.midX, y: bounds.midY)
    let system = AXUIElementCreateSystemWide()
    func requireUncoveredTarget() throws {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit, within(hit, element) else {
            throw HelperFailure.refused("covered", "Something else is drawn over the target", nil, nil)
        }
    }
    try requireUncoveredTarget()
    showPointer(at: bounds)
    overlayClick(bounds)
    CGWarpMouseCursorPosition(point)
    // A popup may have appeared during the glide. Check again before mouse-down.
    try requireUncoveredTarget()
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(40_000)
    }
}

func within(_ hit: AXUIElement, _ target: AXUIElement) -> Bool {
    var current: AXUIElement? = hit
    for _ in 0..<12 {
        guard let node = current else { return false }
        if CFEqual(node, target) { return true }
        current = attribute(node, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return false
}

// Replaces a focused field's text with keystrokes: Command-A, then the text as Unicode key events
// (or Delete to clear), all posted to the field's own process.
func typeText(_ text: String, pid: pid_t) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
        event?.flags = .maskCommand
        event?.postToPid(pid)
        usleep(30_000)
    }
    if text.isEmpty {
        pressKey(51, pid: pid)
        return
    }
    let units = Array(text.utf16)
    var index = 0
    while index < units.count {
        let chunk = Array(units[index..<min(index + 16, units.count)])
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            event?.postToPid(pid)
            usleep(20_000)
        }
        index += 16
    }
}

// One allowlisted key (Return 36, Escape 53, Delete 51) to the target application's process.
func pressKey(_ code: CGKeyCode, pid: pid_t) {
    for down in [true, false] {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.postToPid(pid)
        usleep(30_000)
    }
}

func elementStates(_ element: AXUIElement) -> [String] {
    var states: [String] = []
    if boolean(element, kAXEnabledAttribute) == true { states.append("enabled") }
    if isAppFocused(element) { states.append("focused") }  // the element's own AXFocused can lie
    if boolean(element, kAXSelectedAttribute) == true { states.append("selected") }
    if boolean(element, kAXExpandedAttribute) == true { states.append("expanded") }
    if let value = boolean(element, kAXValueAttribute), value { states.append("checked") }
    return states
}

func targetSignature(_ element: AXUIElement, path: [Int], role: String, subrole: String?, name: String,
                     operations: [String: String]) -> [String: Any] {
    var signature: [String: Any] = ["path": path, "role": role, "name": name, "operations": operations]
    if let subrole { signature["subrole"] = subrole }
    if let identifier = string(element, kAXIdentifierAttribute), !identifier.isEmpty {
        signature["identifier"] = identifier
    }
    if let bounds = elementBounds(element) { signature["bounds"] = boundsDictionary(bounds) }
    return signature
}

func targetKey(path: [Int], role: String) -> String {
    "native:\(path.map(String.init).joined(separator: ".")):\(role)"
}

// Some apps edit in place with a field editor that hangs off the application, not the window
// (Finder's rename box). It is offered as one extra node, path [-1], only while it is the app's
// focused text field and sits inside the scoped window; otherwise it does not exist.
let detachedEditorPath = [-1]

func detachedEditor(window: AXUIElement) -> AXUIElement? {
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success else { return nil }
    let app = AXUIElementCreateApplication(pid)
    guard let raw = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
        return nil
    }
    let editor = raw as! AXUIElement
    let role = normalizedRole(string(editor, kAXRoleAttribute))
    guard ["textfield", "textarea"].contains(role), !within(editor, window) else { return nil }
    // Finder leaves the editor's AXWindow and AXTopLevelUIElement empty, so it is bound to the scoped
    // window by geometry: its whole frame must lie inside that window's frame.
    if let owner = attribute(editor, kAXWindowAttribute), CFGetTypeID(owner) == AXUIElementGetTypeID() {
        return CFEqual(owner as! AXUIElement, window) ? editor : nil
    }
    guard let frame = elementBounds(editor), let windowFrame = elementBounds(window),
          frame.width > 0, windowFrame.contains(frame) else { return nil }
    return editor
}

func resolvePath(root: AXUIElement, path: [Int]) throws -> AXUIElement {
    if path == detachedEditorPath {
        guard let editor = detachedEditor(window: root) else {
            throw HelperFailure.refused("stale_ref", "The in-place editor is no longer open", nil, nil)
        }
        return editor
    }
    var current = root
    for index in path {
        let children = axChildren(current)
        guard index >= 0, index < children.count else {
            throw HelperFailure.refused("stale_ref", "The native AX target path no longer exists", nil, nil)
        }
        current = children[index]
    }
    return current
}

func validateTarget(_ element: AXUIElement, target: [String: Any]) throws {
    let role = normalizedRole(string(element, kAXRoleAttribute))
    let subrole = normalizedSubrole(string(element, kAXSubroleAttribute))
    let name = elementName(element, role: role)
    guard role == target["role"] as? String, name == target["name"] as? String,
          subrole == target["subrole"] as? String else {
        throw HelperFailure.refused("stale_ref", "The native AX target identity changed", nil, nil)
    }
    if let expected = target["identifier"] as? String,
       string(element, kAXIdentifierAttribute) != expected {
        throw HelperFailure.refused("stale_ref", "The native AX target identifier changed", nil, nil)
    }
    if let expected = inputBounds(target["bounds"]),
       elementBounds(element).map({ nearlyEqual($0, expected) }) != true {
        throw HelperFailure.refused("stale_ref", "The native AX target bounds changed", nil, nil)
    }
}

func snapshot(pid: pid_t, processInstance expected: String, windowID: String, bounds: CGRect,
              rootTarget: [String: Any]?, maxDepth: Int) throws -> [String: Any] {
    _ = try application(pid, expected: expected)
    let window = try exactAXWindow(pid: pid, identifier: windowID, expectedBounds: bounds)
    let root: AXUIElement
    let rootPath: [Int]
    if let rootTarget {
        rootPath = rootTarget["path"] as? [Int] ?? []
        root = try resolvePath(root: window, path: rootPath)
        try validateTarget(root, target: rootTarget)
    } else {
        root = window
        rootPath = []
    }

    let snapshotID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    var targets: [String: Any] = [:]
    var sequence = 0
    var nodeCount = 0
    var complete = true
    let deadline = ProcessInfo.processInfo.systemUptime + maxSnapshotSeconds

    // OPEN on a plain folder only navigates; anything else (an app, a script, a package, a document)
    // runs or launches something, so policy treats it as consequential. AXURL is the only real signal.
    func isPlainFolder(_ element: AXUIElement) -> Bool {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXURL" as CFString, &raw) == .success else { return false }
        let url: URL?
        if let value = raw as? URL { url = value } else if let text = raw as? String { url = URL(string: text) } else { url = nil }
        guard let url, url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isPackage != true && values.isSymbolicLink != true
    }

    func visit(_ element: AXUIElement, path: [Int], depth: Int, ancestors: [AXUIElement]) -> [String: Any] {
        nodeCount += 1
        let role = normalizedRole(string(element, kAXRoleAttribute))
        let subrole = normalizedSubrole(string(element, kAXSubroleAttribute))
        let name = elementName(element, role: role)
        let secure = subrole == "securetextfield" ||
            name.range(of: "password|passcode|security code", options: [.regularExpression, .caseInsensitive]) != nil
        let operations = operationMap(element, role: role, subrole: subrole)
        var node: [String: Any] = ["role": role, "name": name, "states": elementStates(element)]
        if let subrole { node["subrole"] = subrole }
        if operations["OPEN"] != nil, isPlainFolder(element) { node["folder"] = true }
        if let value = scalarValue(element, secure: secure) { node["value"] = value }

        let (children, total) = listedChildren(element, closer: rootTarget != nil && depth == 0)
        var included: [[String: Any]] = []
        var omitted = total
        if depth < maxDepth {
            for (index, child) in children {
                if nodeCount >= maxSnapshotNodes || ProcessInfo.processInfo.systemUptime > deadline { break }
                if ancestors.contains(where: { CFEqual($0, child) }) { continue }
                omitted -= 1
                included.append(visit(child, path: path + [index], depth: depth + 1,
                                      ancestors: ancestors + [element]))
            }
        }
        if omitted > 0 {
            complete = false
            node["children_count"] = omitted
        }
        if !included.isEmpty { node["children"] = included }
        if !operations.isEmpty || omitted > 0 {
            sequence += 1
            let reference = "@n\(snapshotID):e\(sequence)"
            node["ref_id"] = reference
            node["operations"] = Array(operations.keys).sorted()
            node["target_key"] = targetKey(path: path, role: role)
            targets[reference] = targetSignature(element, path: path, role: role, subrole: subrole,
                                                 name: name, operations: operations)
        }
        return node
    }

    var tree = visit(root, path: rootPath, depth: 0, ancestors: [])
    if rootTarget == nil, let editor = detachedEditor(window: window) {
        var children = tree["children"] as? [[String: Any]] ?? []
        var node = visit(editor, path: detachedEditorPath, depth: maxDepth, ancestors: [])
        // Display only (identity still uses the element's own name): an unnamed in-place editor
        // reads as what it is, so a model can find it.
        if (node["name"] as? String ?? "").isEmpty { node["name"] = "In-place editor" }
        children.insert(node, at: 0)  // the control being edited is the most relevant one
        tree["children"] = children
    }
    return ["snapshot_id": String(snapshotID), "complete": complete,
            "window": ["id": windowID], "tree": tree, "targets": targets,
            "provenance": ["ax", "macos_helper_native"]]
}

func expandedAccessibility(_ app: AXUIElement) -> Bool {
    var queue = axChildren(app)
    var visited = 0
    while !queue.isEmpty && visited < 600 {
        let element = queue.removeFirst()
        visited += 1
        if string(element, kAXRoleAttribute) == "AXWebArea" { return true }
        queue.append(contentsOf: axChildren(element).prefix(80))
    }
    return false
}

func enableAccessibility(pid: pid_t, expected: String?) throws -> [String: Any] {
    if sessionLocked() {
        throw HelperFailure.refused("session_locked", "The macOS session is locked", "Unlock it and try again", nil)
    }
    let app = try application(pid, expected: expected)
    let element = AXUIElementCreateApplication(pid)
    let attributeName = "AXManualAccessibility"
    let before = boolean(element, attributeName)
    let result = AXUIElementSetAttributeValue(element, attributeName as CFString, kCFBooleanTrue)
    let after = boolean(element, attributeName)
    let expanded = expandedAccessibility(element)
    guard (result == .success && after == true) || expanded else {
        throw HelperFailure.refused("action_not_supported", "Application did not expose expanded accessibility", nil,
                                    ["ax_error": result.rawValue, "attribute_verified": after == true,
                                     "expansion_verified": expanded])
    }
    return ["pid": pid, "process_instance": try processInstance(app),
            "changed": before != true, "verified": true,
            "attribute_verified": after == true, "expansion_verified": expanded]
}

func executeNative(pid: pid_t, processInstance expected: String, windowID: String, bounds: CGRect,
                   target: [String: Any], operation: String, text: String?) throws -> [String: Any] {
    _ = try application(pid, expected: expected)
    let window = try exactAXWindow(pid: pid, identifier: windowID, expectedBounds: bounds)
    guard let path = target["path"] as? [Int] else {
        throw HelperFailure.refused("bad_request", "Native action target has no path", nil, nil)
    }
    let element = try resolvePath(root: window, path: path)
    try validateTarget(element, target: target)
    bringForward(window, pid: pid)
    let role = normalizedRole(string(element, kAXRoleAttribute))
    let subrole = normalizedSubrole(string(element, kAXSubroleAttribute))
    let currentOperations = operationMap(element, role: role, subrole: subrole)
    guard let operations = target["operations"] as? [String: String], let native = operations[operation],
          currentOperations[operation] == native else {
        throw HelperFailure.refused("stale_ref", "Operation is no longer observed on the native AX target", nil, nil)
    }

    if native == "click" {
        try realClick(element, pid: pid)
        return ["dispatch": "delivered", "effect": "pending_verification", "driver": "macos_helper_click"]
    }
    if native == "type" {
        let value = operation == "CLEAR" ? "" : text
        guard let value, !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw HelperFailure.refused("bad_request", "Typing requires text without control characters", nil, nil)
        }
        showPointer(at: elementBounds(element))
        overlaySignal("keys " + typedCaption(value, element: element))
        typeText(value, pid: pid)
        return ["dispatch": "delivered", "effect": "pending_verification", "driver": "macos_helper_type"]
    }
    if native.hasPrefix("key:"), let code = CGKeyCode(native.dropFirst(4)), [36, 53].contains(code) {
        showPointer(at: elementBounds(element))
        overlaySignal(code == 36 ? "keys ⏎ Return" : "keys ⎋ Escape")
        pressKey(code, pid: pid)
        return ["dispatch": "delivered", "effect": "pending_verification", "driver": "macos_helper_key"]
    }
    showPointer(at: elementBounds(element))
    if native == "AXSetValue" {
        overlaySignal("keys " + (operation == "CLEAR" ? "⌫ clear" : typedCaption(text ?? "", element: element)))
    } else {
        overlayClick(elementBounds(element))
    }
    let result: AXError
    if native == "AXSetValue" {
        let value = operation == "CLEAR" ? "" : text
        guard let value else {
            throw HelperFailure.refused("bad_request", "SET_TEXT requires exact text", nil, nil)
        }
        result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFTypeRef)
    } else if native == "AXSetExpanded" {
        result = AXUIElementSetAttributeValue(element, kAXExpandedAttribute as CFString,
                                              (operation == "EXPAND" ? kCFBooleanTrue : kCFBooleanFalse))
    } else if native == "AXSetSelected" {
        result = AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    } else {
        result = AXUIElementPerformAction(element, native as CFString)
    }
    if result == .success {
        return ["dispatch": "delivered", "effect": "pending_verification", "driver": "macos_helper_native"]
    }
    if result == .actionUnsupported || result == .attributeUnsupported || result == .illegalArgument {
        return ["dispatch": "not_delivered", "code": "AX_\(result.rawValue)",
                "driver": "macos_helper_native"]
    }
    return ["dispatch": "delivery_unknown", "code": "AX_\(result.rawValue)",
            "driver": "macos_helper_native"]
}

func requiredScope(_ input: [String: Any]) throws -> (pid_t, String, String, CGRect) {
    guard let pid = input["pid"] as? Int, pid > 0,
          let instance = input["process_instance"] as? String, !instance.isEmpty,
          let windowID = input["window_id"] as? String, !windowID.isEmpty,
          let bounds = inputBounds(input["bounds"]) else {
        throw HelperFailure.refused("bad_request", "Native AX operation requires exact scope evidence", nil, nil)
    }
    return (pid_t(pid), instance, windowID, bounds)
}

func parseRequest(_ text: String) throws -> [String: Any] {
    guard let data = text.data(using: .utf8),
          let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw HelperFailure.refused("bad_request", "Expected one JSON request", nil, nil) }
    return input
}

func request(_ input: [String: Any]) throws -> [String: Any] {
    guard let operation = input["op"] as? String
    else { throw HelperFailure.refused("bad_request", "Expected one JSON request with an op", nil, nil) }

    switch operation {
    case "ping":
        return ["version": protocolVersion, "platform": "macos", "accessibility": AXIsProcessTrusted(),
                "session_locked": sessionLocked()]
    case "displays":
        let found = displays()
        guard !found.isEmpty else {
            throw HelperFailure.refused("incomplete_observation", "macOS returned no attached displays", nil, nil)
        }
        return ["displays": found]
    case "windows":
        guard let app = input["app"] as? String, !app.isEmpty else {
            throw HelperFailure.refused("bad_request", "Window discovery requires an application", nil, nil)
        }
        return ["windows": try windows(appName: app, titles: input["titles"] as? Bool ?? false)]
    case "frontmost":
        guard let app = NSWorkspace.shared.frontmostApplication,
              let name = app.bundleIdentifier ?? app.localizedName else {
            throw HelperFailure.refused("scope_changed", "There is no frontmost application", nil, nil)
        }
        let found = try windows(appName: name, titles: input["titles"] as? Bool ?? false)
        guard let first = found.first(where: { ($0["focused"] as? Bool) == true }) ?? found.first else {
            throw HelperFailure.refused("scope_changed", "The frontmost application has no visible window", nil, nil)
        }
        return ["window": first]
    case "enable_accessibility":
        guard let pid = input["pid"] as? Int else {
            throw HelperFailure.refused("bad_request", "Accessibility setup requires a PID", nil, nil)
        }
        return try enableAccessibility(pid: pid_t(pid), expected: input["process_instance"] as? String)
    case "snapshot":
        let (pid, instance, windowID, bounds) = try requiredScope(input)
        let depth = min(max(input["max_depth"] as? Int ?? 18, 1), 24)
        return try snapshot(pid: pid, processInstance: instance, windowID: windowID, bounds: bounds,
                            rootTarget: input["root_target"] as? [String: Any], maxDepth: depth)
    case "execute":
        let (pid, instance, windowID, bounds) = try requiredScope(input)
        guard let target = input["target"] as? [String: Any],
              let action = input["operation"] as? String else {
            throw HelperFailure.refused("bad_request", "Native AX execution requires a target and operation", nil, nil)
        }
        return try executeNative(pid: pid, processInstance: instance, windowID: windowID, bounds: bounds,
                                 target: target, operation: action, text: input["text"] as? String)
    default:
        throw HelperFailure.refused("bad_request", "Unknown operation \(operation)", nil, nil)
    }
}

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

// One envelope per request, success or refusal. Returns whether the request succeeded.
func respond(_ text: String) -> Bool {
    do {
        emit(["version": protocolVersion, "ok": true, "value": try request(try parseRequest(text))])
        return true
    } catch HelperFailure.refused(let code, let message, let suggestion, let details) {
        var error: [String: Any] = ["code": code, "message": message,
                                    "disposition": ["delivery": "not_delivered", "retry": "unsafe"]]
        if let suggestion { error["suggestion"] = suggestion }
        if let details { error["details"] = details }
        emit(["version": protocolVersion, "ok": false, "error": error])
    } catch {
        emit(["version": protocolVersion, "ok": false,
              "error": ["code": "bridge_error", "message": "macOS helper failed",
                        "disposition": ["delivery": "not_delivered", "retry": "unsafe"]]])
    }
    return false
}

// `helper --serve` stays running and answers one JSON request per line, so a session pays for
// starting the process once instead of on every look and action. Each request is still data, never
// code, and is validated exactly as a one-shot request is. It exits when its input closes.
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--serve" {
    while let line = readLine(strippingNewline: true) {
        if line.isEmpty { continue }
        _ = respond(line)
    }
    exit(0)
}

guard CommandLine.arguments.count == 2 else {
    _ = respond("")
    exit(1)
}
exit(respond(CommandLine.arguments[1]) ? 0 : 1)
