// Safari's own prompts ("Do you want to allow downloads on …?"), which are no part of the page and so never in what the
// page's JavaScript can see: read, and answered with one press.
//
// `safari_prompt --serve` answers one JSON request a line:
//   {"op":"look","window":50}                               the prompt in that window, or none
//   {"op":"press","window":50,"prompt":{…},"button":"Allow"} presses it once, if that very prompt is still there
// Only the window with that number is read, only if it is Safari's, and never what is inside a web page.
import AppKit
import ApplicationServices

struct Refused: Error { let code, message: String }

/// An app that hangs must not hold up the caller: each question to it, and all of a reading, ends after this long.
let patience: Float = 0.25
let budget = 1.0
let mostNodes = 1500

// pure: these take and give plain values only; test/safari_prompt_test.rb runs them.
/// In Unicode scalars, as one letter may carry any number of accents.
let mostText = 1500
/// They take up room and show nothing.
let blanks: Set<UInt32> = [0x115F, 0x1160, 0x2800, 0x3164, 0xFFA0]

/// One line without control characters or those that change the direction of text, which could make it read as another.
func clean(_ text: String) -> String {
    var kept = String.UnicodeScalarView()
    for scalar in text.unicodeScalars.prefix(mostText + 1) where !blanks.contains(scalar.value) {
        switch scalar.properties.generalCategory {
        case .format, .surrogate, .privateUse, .unassigned: break
        case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: kept.append(" ")
        default: kept.append(scalar)
        }
    }
    return String(kept).split(separator: " ").joined(separator: " ")
}

/// More than `clean` keeps.
func isCut(_ text: String) -> Bool { text.unicodeScalars.prefix(mostText + 1).count > mostText }

/// The texts in the order they stand, each once.
func each(_ texts: [String]) -> [String] {
    var seen = Set<String>()
    return texts.map(clean).filter { !$0.isEmpty && seen.insert($0).inserted }
}
/// As much as may be shown, and whether that is all of it.
func bounded(_ texts: [String]) -> (texts: [String], whole: Bool) {
    var left = mostText, shown: [String] = []
    for text in texts {
        let part = text.unicodeScalars.prefix(left)
        shown.append(String(String.UnicodeScalarView(part)))
        if part.count < text.unicodeScalars.count { return (shown, false) }
        left -= part.count
    }
    return (shown, true)
}
// end pure

/// One reading of the window. Whatever was not answered leaves it incomplete, and then nothing but a refusal is offered.
final class Reading {
    private let end = ProcessInfo.processInfo.systemUptime + budget
    private(set) var complete = true
    private var nodes = 0

    func value(_ element: AXUIElement, _ name: String, needed: Bool = false) -> CFTypeRef? {
        guard ProcessInfo.processInfo.systemUptime < end else {
            complete = false
            return nil
        }
        var value: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        // Healthy controls answer a plain failure for a detail they lack.
        if ![.success, .noValue, .attributeUnsupported].contains(answer), needed || answer != .failure { complete = false }
        return answer == .success ? value : nil
    }

    func string(_ element: AXUIElement, _ name: String) -> String { value(element, name) as? String ?? "" }
    func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute, needed: true) as? String ?? "" }

    func children(_ element: AXUIElement) -> [AXUIElement] {
        let found = value(element, kAXChildrenAttribute, needed: true) as? [AXUIElement] ?? []
        nodes += found.count
        guard nodes <= mostNodes else {
            complete = false
            return []
        }
        return found
    }

    func cut() { complete = false }
}

/// The window asked about, and all of Safari's.
struct Place { let window: AXUIElement, all: [AXUIElement] }

/// Safari's window with this number, exactly: two windows may lie in the same place.
func place(_ number: CGWindowID) throws -> Place {
    guard AXIsProcessTrusted() else { throw Refused(code: "no_accessibility", message: "Accessibility is not allowed for this terminal") }
    let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]] ?? []
    guard let record = records.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number }),
        let owner = (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
        NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.Safari"
    else { throw Refused(code: "no_window", message: "Safari has no such window") }
    var value: CFTypeRef?
    let app = AXUIElementCreateApplication(owner)
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement]
    else { throw Refused(code: "unreadable", message: "Safari did not answer Accessibility") }
    // Not in Apple's headers, but the only way from an Accessibility window to its number. Without it there is no guessing.
    typealias Number = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else {
        throw Refused(code: "unsupported", message: "this macOS does not tell which window is which")
    }
    let numberOf = unsafeBitCast(symbol, to: Number.self)
    guard let found = windows.first(where: {
        var its = CGWindowID(0)
        return numberOf($0, &its) == .success && its == number
    }) else { throw Refused(code: "no_window", message: "the window is on another desktop or minimized") }
    return Place(window: found, all: windows)
}

/// The prompt's element: an alert that all of Safari waits for (“leave this page?”), a sheet of the window, or the dialog
/// Safari draws beside the page.
func find(in place: Place, _ reading: Reading) -> (element: AXUIElement, kind: String)? {
    let alert = place.all.first {
        reading.string($0, kAXSubroleAttribute) == kAXDialogSubrole && reading.value($0, kAXModalAttribute) as? Bool == true
    }
    if let alert { return (alert, "alert") }
    var level = reading.children(place.window)
    if let sheet = level.first(where: { reading.role($0) == kAXSheetRole }) { return (sheet, "sheet") }
    var found: [AXUIElement] = []
    for _ in 0..<5 {
        var next: [AXUIElement] = []
        for element in level {
            // Neither the toolbar nor the page, which is in a scroll area: a page could name something of its own so.
            guard !["AXWebArea", kAXScrollAreaRole, kAXToolbarRole, kAXButtonRole, kAXRadioButtonRole,
                    kAXOutlineRole, kAXListRole, kAXTableRole].contains(reading.role(element)) else { continue }
            let name = reading.string(element, kAXIdentifierAttribute)
            if name == "AXSafariModalDialog" { found.append(element) } else if !name.hasPrefix("BrowserView") { next += reading.children(element) }
        }
        if !found.isEmpty { break }
        level = next
    }
    if found.count > 1 { reading.cut() }
    return found.first.map { ($0, "dialog") }
}

struct Prompt {
    let content: [String: Any]
    let buttons: [(name: String, element: AXUIElement)]
}

func prompt(in place: Place) throws -> Prompt? {
    let reading = Reading()
    guard let (top, kind) = find(in: place, reading) else {
        guard reading.complete else { throw Refused(code: "unreadable", message: "Safari's window could not be read in time") }
        return nil
    }
    var texts: [String] = [], buttons: [(name: String, element: AXUIElement)] = [], secure = false
    func walk(_ element: AXUIElement, _ depth: Int) {
        guard depth < 8 else { return reading.cut() }
        for child in reading.children(element) {
            switch reading.role(child) {
            case "AXWebArea": reading.cut()
            case kAXButtonRole:
                var title = reading.string(child, kAXTitleAttribute)
                if title.isEmpty { title = reading.string(child, kAXDescriptionAttribute) }
                if isCut(title) { reading.cut() }
                buttons.append((clean(title), child))
            case kAXStaticTextRole, kAXTextAreaRole: texts.append(reading.string(child, kAXValueAttribute))
            case kAXCheckBoxRole:
                let on = (reading.value(child, kAXValueAttribute) as? NSNumber)?.boolValue == true
                texts.append(reading.string(child, kAXTitleAttribute) + (on ? " [checked]" : " [not checked]"))
            // Something to fill in is for the user.
            case kAXTextFieldRole:
                reading.cut()
                secure = secure || reading.string(child, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            // A choice that would not be in what the user is asked about.
            case kAXPopUpButtonRole, kAXMenuButtonRole, kAXComboBoxRole, kAXRadioButtonRole, kAXRadioGroupRole, kAXSliderRole, "AXLink":
                reading.cut()
            default: walk(child, depth + 1)
            }
        }
    }
    texts.append(reading.string(top, kAXTitleAttribute))
    let title = clean(texts[0])
    walk(top, 0)
    if texts.contains(where: isCut) { reading.cut() }
    let all = each(texts)
    let (shown, whole) = bounded(all)
    if all.isEmpty || !whole || buttons.contains(where: { $0.name.isEmpty || $0.name.unicodeScalars.count > 80 }) { reading.cut() }
    return Prompt(content: ["kind": kind, "title": bounded([title]).texts[0], "texts": shown, "buttons": buttons.map(\.name), "secure": secure,
                            "complete": reading.complete], buttons: buttons)
}

func same(_ first: [String: Any], _ second: [String: Any]) -> Bool { NSDictionary(dictionary: first).isEqual(to: second) }

/// The windows as they are now: an alert that was answered is no longer among them.
func again(_ place: Place) -> Place {
    var owner = pid_t(0), value: CFTypeRef?
    guard AXUIElementGetPid(place.window, &owner) == .success,
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(owner), kAXWindowsAttribute as CFString, &value) == .success,
        let windows = value as? [AXUIElement]
    else { return place }
    return Place(window: place.window, all: windows)
}

/// Presses the button once and says whether the prompt went away.
func press(_ button: String, of expected: [String: Any], in place: Place) throws -> [String: Any] {
    guard let now = try prompt(in: place), same(now.content, expected) else {
        throw Refused(code: "changed", message: "the prompt changed or is gone")
    }
    let named = now.buttons.filter { $0.name == button }
    guard named.count == 1 else { throw Refused(code: "changed", message: "there is no single button of that name") }
    let answer = AXUIElementPerformAction(named[0].element, kAXPressAction as CFString)
    if [.actionUnsupported, .attributeUnsupported].contains(answer) { throw Refused(code: "not_pressed", message: "the button takes no press") }
    // Gone before the press, or by it: nobody knows.
    guard [.success, .cannotComplete].contains(answer) else { return ["gone": false] }
    let end = ProcessInfo.processInfo.systemUptime + 2
    var gone = false
    repeat {
        usleep(50_000)
        // Not readable, or not all of it, is not gone.
        do {
            gone = try prompt(in: again(place)).map { $0.content["complete"] as? Bool == true && !same($0.content, expected) } ?? true
        } catch { continue }
    } while !gone && ProcessInfo.processInfo.systemUptime < end
    return ["gone": gone]
}

func answer(_ line: String) throws -> [String: Any] {
    guard let input = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let number = (input["window"] as? NSNumber)?.uint32Value, number > 0
    else { throw Refused(code: "bad_request", message: "expected a window") }
    let place = try place(number)
    switch input["op"] as? String {
    case "look": return ["prompt": try prompt(in: place)?.content ?? NSNull()]
    case "press":
        guard let button = input["button"] as? String, let expected = input["prompt"] as? [String: Any] else { break }
        return try press(button, of: expected, in: place)
    default: break
    }
    throw Refused(code: "bad_request", message: "expected look or press")
}

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object.merging(["version": "1.0"]) { $1 }, options: [.sortedKeys])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), patience)
while let line = readLine() {
    do { emit(["ok": true, "value": try answer(line)]) } catch let refused as Refused {
        emit(["ok": false, "error": ["code": refused.code, "message": refused.message,
                                     "disposition": ["delivery": "not_delivered", "retry": "unsafe"]]])
    } catch { emit(["ok": false, "error": ["code": "failed", "message": "Safari's prompt could not be read"]]) }
}
