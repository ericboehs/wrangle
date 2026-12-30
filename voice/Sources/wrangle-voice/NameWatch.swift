import AppKit
import ApplicationServices
import VoiceCore

/// While a session listens: the names of the controls in the front window (ScreenNames), read in the background when
/// the front app or window changes and when speech starts. Nothing waits for it. They are kept in memory until the next
/// reading or the end of the session, and are never written or traced.
@MainActor
final class NameWatch {
    var changed: (Expected) -> Void = { _ in }
    private let queue = DispatchQueue(label: "wrangle.names", qos: .userInitiated)
    private var running = false, reading = false, again = false
    private var switching: NSObjectProtocol?
    private var windows: AXObserver?
    private var watched: pid_t = 0
    /// Bumped whenever what is being read is no longer wanted.
    private var generation = 0
    private var woken = Set<pid_t>()

    func start() {
        guard !running, AXIsProcessTrusted() else { return }
        running = true
        // No app holds a reading up for long, whichever element is asked.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.1)
        switching = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The last app's names are not this one's.
                    self.generation += 1
                    self.changed(Expected())
                    self.refresh()
                }
        }
        refresh()
    }

    func stop() {
        running = false
        generation += 1
        if let switching { NSWorkspace.shared.notificationCenter.removeObserver(switching) }
        switching = nil
        unwatch()
        woken = []
        changed(Expected())
    }

    /// One reading at a time; asked for meanwhile, one more follows.
    func refresh() {
        guard running else { return }
        guard !reading else { again = true; return }
        let front = NSWorkspace.shared.frontmostApplication
        guard let front, front.processIdentifier != getpid(),
              ScreenNames.mayRead(app: front.localizedName, bundle: front.bundleIdentifier)
        else { unwatch(); return changed(Expected()) }
        let pid = front.processIdentifier, generation = generation, wake = woken.insert(pid).inserted
        let groups = !ScreenNames.hasMessages(app: front.localizedName, bundle: front.bundleIdentifier)
        watch(pid)
        reading = true
        queue.async { [weak self] in
            // An Electron app has no names until it is asked for them once.
            let built = wake && AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString,
                                                              kCFBooleanTrue) == .success
            let names = Vocabulary.screen(Self.read(pid, groups: groups), isWord: WordList.has)
            Task { @MainActor in
                guard let self else { return }
                self.reading = false
                if self.running, self.generation == generation { self.changed(names) }
                if self.again { self.again = false; self.refresh() }
                guard built else { return }
                try? await Task.sleep(for: .milliseconds(500))
                self.refresh()
            }
        }
    }

    // MARK: Another window in the same app

    private func watch(_ pid: pid_t) {
        guard pid != watched else { return }
        unwatch()
        watched = pid
        var made: AXObserver?
        let told: AXObserverCallback = { _, _, _, watch in
            guard let watch else { return }
            // Its source is on the main run loop.
            MainActor.assumeIsolated { Unmanaged<NameWatch>.fromOpaque(watch).takeUnretainedValue().refresh() }
        }
        guard AXObserverCreate(pid, told, &made) == .success, let made else { return }
        windows = made
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .defaultMode)
        let me = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        // The app may be slow to answer, so not here.
        nonisolated(unsafe) let observer = made
        queue.async {
            AXObserverAddNotification(observer, AXUIElementCreateApplication(pid), kAXFocusedWindowChangedNotification as CFString,
                                      UnsafeMutableRawPointer(bitPattern: me))
        }
    }

    private func unwatch() {
        if let windows { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(windows), .defaultMode) }
        windows = nil
        watched = 0
    }

    // MARK: Reading

    nonisolated private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXHiddenAttribute, kAXChildrenAttribute,
    ]

    /// The names in the front window as they are now, for a request that may be a click on one of them.
    nonisolated static func now(_ pid: pid_t, groups: Bool, rowsOnly: Bool = false) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.1)
            return read(pid, groups: groups, rowsOnly: rowsOnly)
        }.value
    }

    nonisolated private static func read(_ pid: pid_t, groups: Bool, rowsOnly: Bool = false) -> [String] {
        let until = ContinuousClock.now + ScreenNames.budget
        let app = AXUIElementCreateApplication(pid)
        let roots = [kAXFocusedWindowAttribute, kAXMenuBarAttribute].compactMap { name -> AXUIElement? in
            guard let value = copy(app, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        return ScreenNames.names(under: roots, groups: groups, rowsOnly: rowsOnly, expired: { ContinuousClock.now >= until }, read: { node in
            var copied: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, attributes as CFArray, AXCopyMultipleAttributeOptions(), &copied) == .success,
                  let values = copied as? [AnyObject], values.count == 8 else { return nil }
            var origin = CGPoint.zero, size = CGSize.zero
            if CFGetTypeID(values[4]) == AXValueGetTypeID() { AXValueGetValue(values[4] as! AXValue, .cgPoint, &origin) }
            if CFGetTypeID(values[5]) == AXValueGetTypeID() { AXValueGetValue(values[5] as! AXValue, .cgSize, &size) }
            let element = ScreenNames.Element(
                role: values[0] as? String ?? "", subrole: values[1] as? String ?? "", title: values[2] as? String ?? "",
                description: values[3] as? String ?? "", frame: CGRect(origin: origin, size: size),
                hidden: values[6] as? Bool ?? false)
            return (element, values[7] as? [AXUIElement] ?? [])
        }, text: { copy($0, kAXValueAttribute) as? String })
    }

    nonisolated private static func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
