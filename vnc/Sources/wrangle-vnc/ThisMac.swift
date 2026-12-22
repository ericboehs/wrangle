import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import VNCCore

/// `wrangle do --here`: plain requests carried out on this Mac instead of over VNC. Keys go to the app in
/// front, so it stops as soon as that is not the app it was working in.
@MainActor
enum ThisMac {
    static let usage = "usage: this-mac --batch JSON [--app NAME | --front] [--shot OUT.png|jpg]"
    private static var expected: pid_t = 0
    /// Where the last picture came from: pixels per point, and the display's top-left corner in points.
    private static var scale = 2.0
    private static var origin = CGPoint.zero
    /// Kept here because the capture configuration does not hold on to its colour.
    private static let grey = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)

    static func run(_ arguments: [String]) async throws -> Int32 {
        var args = arguments
        var app: String?
        var batch: String?
        var shot: String?
        var front = false
        while let flag = args.first {
            args.removeFirst()
            if flag == "--front" { front = true; continue }
            guard ["--app", "--batch", "--shot"].contains(flag), !args.isEmpty else { throw VNCUsageError(usage) }
            let value = args.removeFirst()
            switch flag {
            case "--app": app = value
            case "--batch": batch = value
            default: shot = value
            }
        }
        guard let batch else { throw VNCUsageError(usage) }
        var parts = try LocalBatch.parse(batch)
        if case .steps = parts[0], app == nil, !front {
            throw VNCUsageError("say which app: --app NAME, or --front for the one in front")
        }
        // Everything that can be wrong is found before anything is opened or sent.
        for case .openApp(let name) in parts { _ = try path(of: name) }
        if let app { _ = try path(of: app) }
        try checkAllowed(looks: shot != nil || parts.contains(where: looks))
        if let app, parts.first != .openApp(app) { parts.insert(.openApp(app), at: 0) }

        for part in parts {
            switch part {
            case .openApp(let name): try await open(app: name, announced: name != app)
            case .openURL(let url): try await open(url: url)
            case .steps(let steps, let first):
                if expected == 0 { expected = frontmost() }
                if try await run(steps, first: first) == false {
                    if let shot { try await save(to: shot) }
                    return 1
                }
            }
        }
        if let shot {
            try await pause(0.4)
            try await save(to: shot)
        }
        return 0
    }

    private static func looks(_ part: LocalPart) -> Bool {
        guard case .steps(let steps, _) = part else { return false }
        return steps.contains { step in
            if case .click = step.action { return true }
            return step.expect != nil
        }
    }

    private static func checkAllowed(looks: Bool) throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true {
            throw VNCTransportError("the screen is locked")
        }
        guard CGPreflightPostEventAccess() else {
            throw VNCTransportError(
                "this terminal may not control the Mac: allow it in System Settings > Privacy & Security > Accessibility")
        }
        guard !looks || CGPreflightScreenCaptureAccess() else {
            throw VNCTransportError(
                "this terminal may not see the screen, which a click by its text needs: allow it in System Settings > Privacy & Security > Screen & System Audio Recording")
        }
    }

    // MARK: Apps

    private static func path(of name: String) throws -> String {
        guard let path = NSWorkspace.shared.fullPath(forApplication: name) else {
            throw VNCUsageError("there is no app named \"\(name)\"")
        }
        return path
    }

    /// The app that has the keyboard. NSWorkspace only learns of a switch when the run loop turns.
    private static func frontmost() -> pid_t {
        CFRunLoopRunInMode(.defaultMode, 0.02, false)
        return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    }

    private static func name(of pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? "another app"
    }

    private static func open(app: String, announced: Bool) async throws {
        let bundle = URL(fileURLWithPath: try path(of: app)).resolvingSymlinksInPath()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let running = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        try await settle(on: running.processIdentifier, named: app)
        if announced { print("open \"\(app)\" ok") }
    }

    private static func open(url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let running = try await NSWorkspace.shared.open(url, configuration: configuration)
        try await settle(on: running.processIdentifier, named: running.localizedName ?? "the browser")
        print("open \(url.absoluteString) ok")
    }

    /// Waits until the app is in front with a window to type into. An app may have none, and that is fine.
    private static func settle(on pid: pid_t, named name: String) async throws {
        let deadline = Date().addingTimeInterval(8)
        while frontmost() != pid {
            guard Date() < deadline else { throw VNCTransportError("\(name) did not come to the front") }
            try await pause(0.05)
        }
        let windows = Date().addingTimeInterval(2)
        while !hasWindow(pid), Date() < windows { try await pause(0.05) }
        try await pause(0.25)
        expected = pid
    }

    private static func hasWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).contains {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
        }
    }

    // MARK: Steps

    /// The last two pictures' text: telling a new match from an old one reads the previous picture again.
    private static var seen: [(hash: String, lines: [OCRLine])] = []

    private static func read(_ frame: Framebuffer) async throws -> [OCRLine] {
        let hash = FrameHash.shortHash(frame)
        if let known = seen.first(where: { $0.hash == hash }) { return known.lines }
        let lines = try await WrangleVNC.recognizeText(frame)
        seen = Array(([(hash, lines)] + seen).prefix(2))
        return lines
    }

    private struct Moved: Error { let to: pid_t }

    private static func run(_ steps: [VNCBatchStep], first: Int) async throws -> Bool {
        let needsPictures = looks(.steps(steps, first: first))
        let before = needsPictures ? try await capture() : Framebuffer(width: 1, height: 1)
        var number = first - 1
        do {
            let outcome = try await VNCBatchRunner.run(
                steps: steps, baseline: before, state: nil, lastPointer: nil, firstNumber: first,
                send: { step, targets in
                    number += 1
                    try await send(step, to: targets.first)
                },
                refresh: { try await capture() },
                pace: { step in try await pause(step.wait ?? 0.2) },
                report: { print($0) },
                recognize: { frame in try await read(frame) })
            return outcome.stoppedAt == nil
        } catch let moved as Moved {
            print("step \(number) STOPPED: \(name(of: moved.to)) came to the front instead of \(name(of: expected))")
            return false
        }
    }

    private static func checkFront() throws {
        let now = frontmost()
        if now != expected { throw Moved(to: now) }
    }

    private static func send(_ step: VNCBatchStep, to target: VNCBatchPoint?) async throws {
        try checkFront()
        switch step.action {
        case .key(let combo, let keysyms):
            try press(keysyms, combo: combo)
            // cmd+tab, cmd+q and a launcher's key are meant to change the app in front.
            if keysyms.contains(Keysyms.meta) {
                try await pause(0.15)
                expected = frontmost()
            }
        case .type(_, let runs):
            guard !IsSecureEventInputEnabled() else {
                throw VNCTransportError("a password field has the keyboard; wrangle does not type there")
            }
            for run in runs {
                switch run {
                case .keys(let keysyms): try await type(keysyms.map(text(of:)))
                case .paste(let text): try await type(text.map(String.init))
                }
            }
        case .click(_, let button, let count):
            guard let target else { return }
            let point = CGPoint(x: origin.x + Double(target.x) / scale, y: origin.y + Double(target.y) / scale)
            try await click(at: point, right: button == 4, count: count)
            try await pause(0.15)
            expected = frontmost()
        default:
            throw VNCUsageError(usage)
        }
    }

    private static func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Input

    private static let codes: [UInt32: Int] = [
        Keysyms.return: kVK_Return, Keysyms.tab: kVK_Tab, Keysyms.escape: kVK_Escape, 0x20: kVK_Space,
        Keysyms.backspace: kVK_Delete, Keysyms.delete: kVK_ForwardDelete, Keysyms.home: kVK_Home,
        Keysyms.end: kVK_End, Keysyms.pageUp: kVK_PageUp, Keysyms.pageDown: kVK_PageDown,
        Keysyms.left: kVK_LeftArrow, Keysyms.right: kVK_RightArrow, Keysyms.up: kVK_UpArrow,
        Keysyms.down: kVK_DownArrow,
        0xFFBE: kVK_F1, 0xFFBF: kVK_F2, 0xFFC0: kVK_F3, 0xFFC1: kVK_F4, 0xFFC2: kVK_F5, 0xFFC3: kVK_F6,
        0xFFC4: kVK_F7, 0xFFC5: kVK_F8, 0xFFC6: kVK_F9, 0xFFC7: kVK_F10, 0xFFC8: kVK_F11, 0xFFC9: kVK_F12,
    ]
    private static let flags: [UInt32: CGEventFlags] = [
        Keysyms.meta: .maskCommand, Keysyms.control: .maskControl, Keysyms.alt: .maskAlternate,
        Keysyms.shift: .maskShift,
    ]

    /// Which key gives a character depends on the keyboard layout: cmd+t is not the same key on Dvorak.
    private static let layout: [String: (code: Int, shift: Bool)] = {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var found: [String: (code: Int, shift: Bool)] = [:]
        data.withUnsafeBytes { bytes in
            guard let keyboard = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for shift in [false, true] {
                for code in 0..<Int(kVK_ANSI_KeypadDecimal) {
                    var dead: UInt32 = 0
                    var length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        keyboard, UInt16(code), UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0,
                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                    guard status == noErr, length > 0 else { continue }
                    let text = String(utf16CodeUnits: characters, count: length)
                    if found[text] == nil { found[text] = (code, shift) }
                }
            }
        }
        return found
    }()

    private static func press(_ keysyms: [UInt32], combo: String) throws {
        guard let last = keysyms.last else { return }
        var held = keysyms.dropLast().reduce(into: CGEventFlags()) { $0.formUnion(flags[$1] ?? []) }
        let code: Int
        if let named = codes[last] {
            code = named
        } else if let key = layout[text(of: last).lowercased()] ?? layout[text(of: last)] {
            code = key.code
            if key.shift { held.insert(.maskShift) }
        } else {
            throw VNCUsageError("this keyboard has no key for \(combo)")
        }
        // Modifiers are pressed and let go as keys of their own. Setting only the flags on the key, up and
        // down, leaves macOS believing Command is still held, for the user's own typing too.
        let modifiers = modifierKeys.filter { held.contains($0.flag) }
        var now: CGEventFlags = []
        for modifier in modifiers {
            now.insert(modifier.flag)
            post(modifier.code, down: true, flags: now)
        }
        post(code, down: true, flags: now)
        post(code, down: false, flags: now)
        for modifier in modifiers.reversed() {
            now.remove(modifier.flag)
            post(modifier.code, down: false, flags: now)
        }
    }

    private static let modifierKeys: [(flag: CGEventFlags, code: Int)] = [
        (.maskControl, kVK_Control), (.maskAlternate, kVK_Option), (.maskShift, kVK_Shift),
        (.maskCommand, kVK_Command),
    ]

    private static func post(_ code: Int, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
        // Arrows and page keys carry marks of their own, which stay.
        let own = event?.flags.intersection([.maskSecondaryFn, .maskNumericPad]) ?? []
        event?.flags = flags.union(own)
        event?.post(tap: .cghidEventTap)
    }

    private static func text(of keysym: UInt32) -> String {
        switch keysym {
        case Keysyms.return: return "\n"
        case Keysyms.tab: return "\t"
        default: return Unicode.Scalar(keysym >= 0x0100_0000 ? keysym - 0x0100_0000 : keysym).map(String.init) ?? ""
        }
    }

    private static func type(_ characters: [String]) async throws {
        for (index, character) in characters.enumerated() {
            // Looked at often, so that text does not run on into an app that has just come to the front.
            if index % 8 == 0 { try checkFront() }
            if let code = ["\n": kVK_Return, "\t": kVK_Tab][character] {
                try press([code == kVK_Return ? Keysyms.return : Keysyms.tab], combo: "")
            } else {
                let units = Array(character.utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.post(tap: .cghidEventTap)
                }
            }
            try await pause(0.012)
        }
    }

    private static func click(at point: CGPoint, right: Bool, count: Int) async throws {
        let button: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button)?
            .post(tap: .cghidEventTap)
        try await pause(0.05)
        for number in 1...max(1, count) {
            for type: CGEventType in right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(number))
                event?.post(tap: .cghidEventTap)
                try await pause(0.02)
            }
        }
    }

    // MARK: Looking

    /// The app in front and the menu bar, and nothing else: a click by text must not land in another app.
    private static func picture() async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let pid = expected == 0 ? frontmost() : expected
        guard let app = content.applications.first(where: { $0.processID == pid }) else {
            throw VNCTransportError("\(name(of: pid)) shows no window")
        }
        let window = content.windows.first { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
        let middle = window.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        guard let display = content.displays.first(where: { screen in middle.map(screen.frame.contains) ?? true })
            ?? content.displays.first
        else { throw VNCTransportError("there is no display") }
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        if #available(macOS 14.2, *) { filter.includeMenuBar = true }
        let configuration = SCStreamConfiguration()
        scale = Double(filter.pointPixelScale)
        origin = display.frame.origin
        configuration.width = Int(display.frame.width * scale)
        configuration.height = Int(display.frame.height * scale)
        configuration.showsCursor = false
        // The menu bar is see-through: grey keeps its text readable whether the wallpaper makes it black or white.
        configuration.backgroundColor = grey
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private static func capture() async throws -> Framebuffer {
        let image = try await picture()
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw VNCTransportError("cannot read the screen") }
        var frame = Framebuffer(width: image.width, height: image.height)
        frame.putImage(x: 0, y: 0, width: image.width, height: image.height, pixels: pixels)
        return frame
    }

    private static func save(to path: String) async throws {
        let image = try await picture()
        try WrangleVNC.writeImage(image: image, to: path)
        print("shot \(path) \(image.width)x\(image.height)")
    }
}
