import AppKit
import ApplicationServices
import VoiceCore

@MainActor
enum NamedWindow {
    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func child(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let item = value(element, key), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }

    static func raiseNext(in app: NSRunningApplication) async throws {
        let owner = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(owner, 0.25)
        guard let windows = value(owner, kAXWindowsAttribute) as? [AXUIElement],
              let current = child(owner, kAXFocusedWindowAttribute) else { throw Problem("Cannot identify the front window.") }
        let ordinary = windows.filter {
            value($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole &&
                value($0, kAXMinimizedAttribute) as? Bool == false
        }
        guard let index = ordinary.firstIndex(of: current) else { throw Problem("The front window isn't an ordinary window.") }
        guard ordinary.count > 1 else { throw Problem("There's only one window open.") }
        let target = ordinary[(index + 1) % ordinary.count]
        try Task.checkCancellation()
        guard app.isActive, child(owner, kAXFocusedWindowAttribute) == current else { throw Problem("The window changed.") }
        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        if app.isActive { _ = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue) }
        for _ in 0..<16 {
            try Task.checkCancellation()
            guard app.isActive else { break }
            if child(owner, kAXFocusedWindowAttribute) == target, child(owner, kAXMainWindowAttribute) == target { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw Problem("Couldn't verify that the other window is in front.")
    }

    /// nil means nothing was attempted. Once AXPress is sent, even a timeout must not invite another try.
    static func close(_ name: String, rules: EarlyDestinations) async -> Bool? {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }
        guard apps.count == 1, let app = apps.first, app.processIdentifier != getpid(),
              let file = app.bundleURL?.deletingPathExtension().lastPathComponent, let bundle = app.bundleIdentifier,
              ScreenNames.maySearch(name, file: file, bundle: bundle, rules: rules) else { return nil }
        let owner = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(owner, 0.25)
        func target() -> AXUIElement? {
            guard let windows = value(owner, kAXWindowsAttribute) as? [AXUIElement],
                  SpecialName.canClose(active: app.isActive, windows: windows.count) else { return nil }
            if !app.isActive { return windows.first }
            guard let focused = child(owner, kAXFocusedWindowAttribute), windows.contains(focused) else { return nil }
            return focused
        }
        guard let window = target(), value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let button = child(window, kAXCloseButtonAttribute), value(button, kAXEnabledAttribute) as? Bool == true,
              value(button, kAXSubroleAttribute) as? String == kAXCloseButtonSubrole,
              target() == window, !Task.isCancelled else { return nil }
        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        for _ in 0..<24 {
            if let windows = value(owner, kAXWindowsAttribute) as? [AXUIElement], !windows.contains(window) {
                return true
            }
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
