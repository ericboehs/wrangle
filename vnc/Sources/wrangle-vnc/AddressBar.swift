import AppKit
import VNCCore

extension ThisMac {
    /// Command-L goes only to this process. Neither text nor Return is a keyboard event: even if focus moves
    /// after the last check, the only object that can receive either is the browser's own toolbar field.
    static func address(_ text: String?, enter: Bool) async throws {
        var failure = VNCTransportError("Cannot verify this Safari window’s address bar. Nothing typed.")
        let app = AXUIElementCreateApplication(expected)
        guard let bundle = NSRunningApplication(processIdentifier: expected)?.bundleIdentifier?.lowercased(),
            ["com.apple.safari", "com.apple.safaritechnologypreview"].contains(bundle),
            let window = element(attribute(app, kAXFocusedWindowAttribute)) else { throw failure }
        func checkWindow() throws {
            try checkFront()
            guard let now = element(attribute(app, kAXFocusedWindowAttribute)), CFEqual(window, now),
                attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                attribute(window, kAXModalAttribute) as? Bool == false,
                !children(window).contains(where: { role($0) == kAXSheetRole }) else { throw failure }
        }
        func focused() -> AXUIElement? {
            guard let field = element(attribute(app, kAXFocusedUIElementAttribute)), role(field) == kAXTextFieldRole,
                attribute(field, kAXFocusedAttribute) as? Bool == true,
                attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                let owner = element(attribute(field, kAXWindowAttribute)), CFEqual(owner, window) else { return nil }
            let id = attribute(field, kAXIdentifierAttribute) as? String
            guard FocusGuard.addressIdentifiers.contains(id ?? "") else { return nil }
            var node = field, toolbar = false
            for _ in 0..<12 {
                guard let parent = element(attribute(node, kAXParentAttribute)) else { return nil }
                if CFEqual(parent, window) { return toolbar ? field : nil }
                switch role(parent) {
                case kAXToolbarRole: toolbar = true
                case kAXGroupRole, kAXSplitGroupRole: break
                default: return nil
                }
                node = parent
            }
            return nil
        }
        try checkWindow()
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: false) else { throw failure }
        for event in [down, up] {
            event.flags = .maskCommand
            event.postToPid(expected)
        }
        failure = VNCTransportError("Cannot verify Safari’s address bar after Command-L. No text sent; focus or selection may have changed.")
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            try checkWindow()
            guard let field = focused() else { continue }
            guard let text else { return }
            guard let old = attribute(field, kAXValueAttribute) as? String else { throw failure }
            var all = CFRange(location: 0, length: old.utf16.count)
            guard let selection = AXValueCreate(.cfRange, &all),
                AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection) == .success,
                attribute(field, kAXSelectedTextAttribute) as? String == old,
                let now = focused(), CFEqual(field, now) else { throw failure }
            try checkWindow()
            guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
                throw VNCTransportError("Could not confirm the replacement. Check Safari’s address bar.")
            }
            guard enter else { return }
            guard (try? checkWindow()) != nil, let final = focused(), CFEqual(field, final),
                attribute(field, kAXValueAttribute) as? String == text else {
                throw VNCTransportError("Address text sent, but focus or text changed. Check Safari before pressing Enter.")
            }
            guard AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success else {
                throw VNCTransportError("Could not confirm navigation. Check Safari’s address bar.")
            }
            return
        }
        throw failure
    }
}
