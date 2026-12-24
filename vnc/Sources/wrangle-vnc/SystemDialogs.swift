import AppKit
import ScreenCaptureKit
import VNCCore

/// The dialog of another process on top of this Mac's screen, for ThisMac: in its pictures, and what a click or a key
/// there needs. What counts as one, and what may be pressed, is SystemDialog's to say.
@MainActor
enum SystemDialogs {
    /// The dialog in the last picture.
    private(set) static var shown: ScreenWindow?
    /// The dialog has a button by the very name asked for: pictures hold it alone, on whichever display it is.
    private static var alone: ScreenWindow?
    /// The dialog this step's click goes to. The click is not sent anywhere else.
    private(set) static var target: ScreenWindow?
    static var owners: SystemDialog.Owners?

    // MARK: Finding it

    private static func windows() -> [ScreenWindow] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []).compactMap(window)
    }

    static func find(front: pid_t) -> ScreenWindow? {
        guard let found = SystemDialog.find(windows(), front: front, facts: { facts($0) }),
            owners?.hides(found) != true
        else { return nil }
        return found
    }

    private static var programs: [pid_t: (bundle: String, system: Bool, regular: Bool)] = [:]

    private static func window(_ entry: [String: Any]) -> ScreenWindow? {
        guard let number = entry[kCGWindowNumber as String] as? Int, let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
            pid != getpid(), let box = entry[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: box)
        else { return nil }
        let program = programs[pid] ?? {
            let app = NSRunningApplication(processIdentifier: pid)
            var buffer = [CChar](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            let path = length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            return (app?.bundleIdentifier ?? "", system, app?.activationPolicy == .regular)
        }()
        programs[pid] = program
        return ScreenWindow(
            number: number, pid: pid, owner: entry[kCGWindowOwnerName as String] as? String ?? "", bundle: program.bundle,
            layer: entry[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
            alpha: entry[kCGWindowAlpha as String] as? Double ?? 1, system: program.system, regular: program.regular)
    }

    // MARK: Reading it

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(attribute(element, kAXPositionAttribute)), AXValueGetValue(position, .cgPoint, &point),
            let extent = axValue(attribute(element, kAXSizeAttribute)), AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func texts(_ element: AXUIElement, value: Bool) -> [String] {
        ([kAXTitleAttribute, kAXDescriptionAttribute] + (value ? [kAXValueAttribute] : []))
            .compactMap { attribute(element, $0) as? String }
    }

    private static var known: [String: DialogFacts] = [:]

    private static func element(_ window: ScreenWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.first {
            frame($0).map { abs($0.minX - window.bounds.minX) < 3 && abs($0.minY - window.bounds.minY) < 3
                && abs($0.width - window.bounds.width) < 3 && abs($0.height - window.bounds.height) < 3 } ?? false
        }
    }

    /// `fresh`: read again before a decision; finding the dialog for each picture may use what was read before.
    private static func facts(_ window: ScreenWindow, fresh: Bool = false) -> DialogFacts? {
        let key = "\(window.number) \(window.bounds)"
        if !fresh, let facts = known[key] { return facts }
        guard let found = element(window) else { return nil }
        var facts = DialogFacts(subrole: attribute(found, kAXSubroleAttribute) as? String,
                                modal: attribute(found, kAXModalAttribute) as? Bool == true)
        let deadline = Date().addingTimeInterval(1)
        var queue = [found]
        var index = 0
        while index < queue.count {
            guard index < 200, Date() < deadline else { facts.complete = false; break }
            let node = queue[index]
            index += 1
            if attribute(node, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
                facts.password = true
                continue
            }
            let role = attribute(node, kAXRoleAttribute) as? String
            if role == kAXButtonRole {
                facts.buttons += FocusGuard.nonBlank(texts(node, value: false))
            } else {
                facts.texts += FocusGuard.nonBlank(texts(node, value: true))
            }
            queue += attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        known[key] = facts
        return facts
    }

    // MARK: Its place in the pictures

    /// Before the steps of a request: a first click on a name one of the dialog's buttons has goes to the dialog.
    static func begin(_ steps: [VNCBatchStep], front: pid_t) {
        alone = nil
        target = nil
        // A number counts places on the whole screen, not in the dialog.
        guard case .click(.says(let query), _, _) = steps.first?.action, steps.first?.number == nil,
            let dialog = find(front: front),
            SystemDialog.hasButton(query, facts(dialog))
        else { return }
        alone = dialog
    }

    /// The step is over: pictures hold the app in front again.
    static func end() {
        alone = nil
        target = nil
    }

    /// The window to look for a button's name in, when the pictures hold the dialog alone: never the app behind it.
    static var root: (dialog: ScreenWindow, element: AXUIElement?)? { alone.map { ($0, element($0)) } }

    /// The windows a picture holds: those of the app in front, and of the dialog's process only the dialog.
    static func content(front: pid_t, in content: SCShareableContent)
        -> (apps: [SCRunningApplication], without: [SCWindow], middle: CGPoint?)
    {
        shown = find(front: front)
        if alone?.number != shown?.number { alone = nil }
        let app = content.applications.first { $0.processID == front }
        guard let shown, let window = content.windows.first(where: { Int($0.windowID) == shown.number }),
            let owner = window.owningApplication
        else { return ([app].compactMap { $0 }, [], nil) }
        let without = shown.pid == front && alone == nil ? [] : content.windows.filter {
            $0.owningApplication?.processID == shown.pid && $0.windowID != window.windowID
        }
        let apps = alone != nil || shown.pid == front ? [owner] : [app, owner].compactMap { $0 }
        return (apps, without, alone != nil || app == nil ? CGPoint(x: shown.bounds.midX, y: shown.bounds.midY) : nil)
    }

    // MARK: What a step there needs

    /// A click that lands in the dialog: throws what is never pressed, returns what to ask. `lines`: what the screen
    /// reads there, when accessibility says nothing. `answered`: the user said yes to a button in a dialog, so the
    /// click goes there or nowhere.
    static func clickReasons(at point: CGPoint, lines: [String], front: pid_t, agent: Bool, answered: Bool) throws -> [String?] {
        target = nil
        guard let dialog = find(front: front) ?? shown, dialog.bounds.contains(point) else {
            guard !answered else { throw gone }
            let app = NSRunningApplication(processIdentifier: front)
            guard !SystemDialog.prompts(owner: app?.localizedName ?? "", bundle: app?.bundleIdentifier ?? "") else {
                throw VNCTransportError("that's a system prompt that cannot be read; click it yourself")
            }
            return []
        }
        // The name was read in the picture, so a dialog that came after it is not the one meant.
        guard dialog.number == shown?.number, dialog.bounds == shown?.bounds else {
            throw VNCTransportError("a system dialog just appeared or moved there; nothing was clicked")
        }
        target = dialog
        return [try reason(dialog, label: label(at: point, in: dialog) ?? lines, agent: agent)]
    }

    private static func reason(_ dialog: ScreenWindow, label: [String], agent: Bool) throws -> String? {
        switch SystemDialog.answer(dialog, facts(dialog, fresh: true), label: label, agent: agent, owners: owners) {
        case .press: return nil
        case .ask(let reason): return reason
        case .refuse(let reason):
            throw VNCTransportError(agent ? "Blocked: \(reason). Do not try to get around this; tell the user." : reason)
        }
    }

    private static func label(at point: CGPoint, in dialog: ScreenWindow) -> [String]? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        var pid: pid_t = 0
        guard let hit, AXUIElementGetPid(hit, &pid) == .success, pid == dialog.pid else { return nil }
        let said = FocusGuard.nonBlank(texts(hit, value: false))
        return said.isEmpty ? nil : said
    }

    /// Right before the button goes down. `other`: who would get the click, if not the app in front. True when it is
    /// the dialog the step was checked for, still there, with nothing new to ask.
    static func takes(_ point: CGPoint, other: pid_t?, front: pid_t, lines: [String], agent: Bool, allowed: [String]) throws -> Bool {
        guard let target else { return false }
        guard (other ?? front) == target.pid, let now = find(front: front), now.number == target.number,
            now.bounds == target.bounds, now.bounds.contains(point)
        else { throw VNCTransportError("the system dialog changed or went away; nothing more was clicked") }
        let reason = try reason(now, label: label(at: point, in: now) ?? lines, agent: agent)
        guard reason.map({ allowed.contains($0) }) ?? true else {
            throw VNCTransportError("the system dialog changed while it was asked about; nothing more was clicked")
        }
        return true
    }

    /// No dialog is there any more, so a yes to one of its buttons is for nothing.
    static func isGone(front: pid_t) -> Bool { find(front: front) == nil }

    static let gone = VNCTransportError("the system dialog you said yes to is gone; nothing was sent")

    /// Return, Space and typed text when the dialog has the keyboard, or may have it. `answered`: as for a click.
    static func keyReasons(presses: Bool, front: pid_t, agent: Bool, answered: Bool) throws -> [String?] {
        guard let dialog = find(front: front) else {
            guard !answered else { throw gone }
            return []
        }
        var focused: CFTypeRef?
        var pid: pid_t = 0
        if AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() { AXUIElementGetPid(focused as! AXUIElement, &pid) }
        guard dialog.pid == front || dialog.pid == pid || pid == 0, presses || agent else {
            guard !answered else { throw gone }
            return []
        }
        return [try reason(dialog, label: ["Return or Space"], agent: agent)]
    }

    static func passwordPrompt(front: pid_t) -> Bool {
        windows().contains(where: SystemDialog.asksPassword)
            || find(front: front).map { SystemDialog.kind($0, facts($0)) == .password } ?? false
    }

    /// A password prompt is often left out of pictures: a name not found says why.
    static func explain(_ line: String, front: pid_t) -> String {
        guard line.contains("STOPPED: nothing on the screen says"), passwordPrompt(front: front) else { return line }
        return line + "; if you mean the dialog, that's a system password prompt; click it yourself"
    }
}
