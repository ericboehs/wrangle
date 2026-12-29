import AppKit
import VNCCore
import os

/// The macOS cursor, out of sight while the blue pointer shows where wrangle is. CGDisplayHideCursor does nothing for a
/// program that is not in front, unless its connection to the window server says SetsCursorInBackground. That is not a
/// public call: it is looked up at run time, and without it the cursor stays visible. The window server shows the
/// cursor again when the program that hid it is gone, however it went.
enum MacCursor {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let allowed: Bool = {
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(anywhere, "CGSMainConnectionID"), let set = dlsym(anywhere, "CGSSetConnectionProperty")
        else { return false }
        let own = unsafeBitCast(connection, to: Connection.self)()
        return unsafeBitCast(set, to: SetProperty.self)(own, own, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    /// Hiding counts up and showing counts down, so each is called once.
    static func hide() -> Bool { allowed && CGDisplayHideCursor(CGMainDisplayID()) == .success }
    /// An app that opens a menu makes macOS show the cursor again, whoever hid it.
    static func hideAgain() {
        guard visible?() == 1 else { return }
        show()
        _ = hide()
    }

    private static let visible: (@convention(c) () -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible")
        .map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }

    static func show() { CGDisplayShowCursor(CGMainDisplayID()) }

    static var place: CGPoint? { CGEvent(source: nil)?.location }

    /// Someone holds a button: a mouse put elsewhere now would drag.
    static var pressed: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
    }

    static var displays: [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// Puts it there without an event: nothing is pressed, dragged or hovered over, and nobody takes it for the user.
    static func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        // Else macOS ignores the user's own mouse for a quarter of a second.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

/// The user's mouse during one request on this Mac: where he left it, and whether its cursor is hidden.
final class Mouse: Sendable {
    /// In a run of the agent the mouse goes back when the whole run ends, not after each tool: PointerKeeper does it.
    private static let kept = ProcessInfo.processInfo.environment["WRANGLE_POINTER_KEPT"] == "1"

    private struct State {
        var home = PointerHome()
        var hidden = false
        var watching = false
        /// The blue pointer has gone by then, so the cursor comes back.
        var until = Date.distantPast
        /// The user took the mouse: his cursor stays visible for the rest of the request.
        var users = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pointer: AgentPointer

    init(_ pointer: AgentPointer) { self.pointer = pointer }

    /// The mouse is about to be put there by an event.
    func put(at point: CGPoint) {
        guard let now = MacCursor.place else { return }
        state.withLockUnchecked {
            // Between two looks of the watch.
            if $0.home.movedByUser(now) { Self.give(&$0) }
            $0.home.put(point, now: now)
        }
    }

    var last: CGPoint? { state.withLockUnchecked { $0.home.last } }

    /// Whether the user moved it since wrangle put it somewhere.
    var isTheUsers: Bool {
        guard let now = MacCursor.place else { return false }
        return state.withLockUnchecked { $0.home.movedByUser(now) }
    }

    /// The blue pointer is about to move: only one of the two is to be seen.
    func hide() {
        guard let now = MacCursor.place else { return }
        let watch = state.withLockUnchecked { state in
            guard !state.users else { return false }
            if state.home.last == nil { state.home.put(now, now: now) }
            state.until = Date().addingTimeInterval(pointer.shown)
            if !state.hidden { state.hidden = MacCursor.hide() }
            defer { state.watching = state.watching || state.hidden }
            return state.hidden && !state.watching
        }
        // On a thread of its own, as a check may keep the main one busy for a second.
        if watch { Thread.detachNewThread { [self] in while look() { usleep(8000) } } }
    }

    /// Shows the cursor as soon as the user moves the mouse, or the blue pointer has faded.
    private func look() -> Bool {
        guard let now = MacCursor.place else { return true }
        return state.withLockUnchecked { state in
            guard state.hidden else {
                state.watching = false
                return false
            }
            if state.home.movedByUser(now) {
                Self.give(&state)
            } else if Date() > state.until {
                Self.show(&state)
            } else {
                MacCursor.hideAgain()
            }
            return true
        }
    }

    private static func give(_ state: inout State) {
        state.users = true
        show(&state)
    }

    private static func show(_ state: inout State) {
        guard state.hidden else { return }
        MacCursor.show()
        state.hidden = false
    }

    /// The request is over: the mouse goes back, unless the user has moved it, and only then is its cursor shown.
    func end() {
        guard !Self.kept else { return }
        // An event posted just before a stop would take the mouse there after it was put back.
        for _ in 0..<10 {
            guard let now = MacCursor.place, state.withLockUnchecked({ $0.home.underWay(now) }) else { break }
            usleep(5000)
        }
        state.withLockUnchecked { state in
            let used = state.home.last != nil
            if !MacCursor.pressed, let now = MacCursor.place,
                let home = state.home.back(from: now, displays: MacCursor.displays) {
                MacCursor.warp(to: home)
            }
            state.home = PointerHome()
            // Nothing may hide it again while the program leaves.
            Self.give(&state)
            if used { pointer.rest() }
        }
    }
}

/// `this-mac --keep-pointer`: does for a whole run of the agent, each step of which is a program of its own, what Mouse
/// does for one request, so that a menu or panel one step opened is still there for the next. `wrangle agent` starts it
/// before the first step and closes its stdin at the end; it says "ready" once it watches. Wrangle's own mouse events
/// carry a mark; any other is the user's. It never posts one.
@MainActor
enum PointerKeeper {
    private static var home = PointerHome()
    private static var hidden = false
    private static var until = Date.distantPast
    /// Not hidden again right after the user moved it.
    private static var usersUntil = Date.distantPast

    static func run(_ pointer: AgentPointer) -> Int32 {
        // The end of stdin ends it, also after a stop: the mouse goes back when the last tool has let go of it.
        for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, SIG_IGN) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let start = MacCursor.place else { return 1 }
        home.taken(at: start)
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
        ]) { event in
            guard let event = event.cgEvent else { return }
            let place = event.location
            let ours = event.getIntegerValueField(.eventSourceUserData) == PointerHome.mark
            MainActor.assumeIsolated { ours ? put(at: place, pointer) : taken(at: place) }
        }
        guard monitor != nil else { return 1 }
        print("ready")
        fflush(stdout)
        while !ended() {
            turn(app, for: 0.01)
            if hidden { Date() > until ? show() : MacCursor.hideAgain() }
        }
        // What was posted last may still be on its way.
        for _ in 0..<5 { turn(app, for: 0.01) }
        let used = home.last != nil
        if !MacCursor.pressed, let now = MacCursor.place, let back = home.back(from: now, displays: MacCursor.displays) {
            MacCursor.warp(to: back)
        }
        show()
        if used { pointer.rest() }
        return 0
    }

    private static func turn(_ app: NSApplication, for seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { app.sendEvent(event) }
    }

    private static func ended() -> Bool {
        var input = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        guard poll(&input, 1, 0) > 0 else { return false }
        var byte: UInt8 = 0
        return read(0, &byte, 1) <= 0
    }

    private static func put(at place: CGPoint, _ pointer: AgentPointer) {
        home.put(place, now: home.last ?? home.home ?? place)
        guard Date() > usersUntil, pointer.leads else { return }
        until = Date().addingTimeInterval(pointer.shown)
        if !hidden { hidden = MacCursor.hide() }
    }

    private static func taken(at place: CGPoint) {
        // A mouse that trembles or a click where it stands takes nothing.
        guard home.last == nil || home.movedByUser(place) else { return }
        home.taken(at: place)
        usersUntil = Date().addingTimeInterval(1)
        show()
    }

    private static func show() {
        guard hidden else { return }
        MacCursor.show()
        hidden = false
    }
}
