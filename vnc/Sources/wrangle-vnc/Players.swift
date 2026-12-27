import AppKit
import VNCCore

@MainActor
enum Players {
    enum Outcome { case done, nothingPressed, explain(String), unconfirmed }

    static func perform(_ action: Playback, target: Playback.Target?, focusedClick: Bool = false) async throws -> Outcome {
        let deadline = ContinuousClock.now + .milliseconds(1400)
        ThisMac.limitAccessibility(to: 0.12)
        defer { ThisMac.limitAccessibility(to: nil) }
        guard !ThisMac.checkOnly, SystemDialogs.find(front: ThisMac.expected) == nil,
            ThisMac.menuWindows().isEmpty else { return .nothingPressed }

        if focusedClick {
            let video: YouTube.Player
            do {
                guard let found = try YouTube.focused(until: deadline) else { return .nothingPressed }
                video = found
            } catch { return .explain("Cannot check the front browser window; nothing pressed") }
            return try await press(action, .init(.youtube, video.offered), until: deadline) {
                guard let window = NamedElements.element(NamedElements.copy(video.app, kAXFocusedWindowAttribute)),
                    CFEqual(window, video.window) else { return nil }
                return video.current().map { (video.button, $0) }
            }
        }
        var videos: [YouTube.Player] = []
        var apps = target == .youtube ? [] : MusicPlayer.running(target)
        if let front = apps.first(where: { $0.process.processIdentifier == ThisMac.expected }) {
            apps = [front]
        } else if target == nil || target == .youtube {
            guard let found = YouTube.players(until: deadline) else {
                return .explain("Could not check all browser windows; nothing pressed")
            }
            videos = found
        }
        if videos.first?.focused == true { apps = [] }
        let candidates = videos.map { Playback.Candidate(.youtube, $0.offered, focused: $0.focused) } + apps.map(\.candidate)
        guard ContinuousClock.now < deadline else { return .explain("Player check timed out; nothing pressed") }
        switch action.decide(candidates, named: target != nil) {
        case .missing:
            if let target, target != .youtube {
                return .explain(target == .either ? "Neither Music nor Spotify is running" : "\(target.rawValue) is not running")
            }
            return .nothingPressed
        case .explain(let message): return .explain(message)
        case .use(let index):
            if videos.indices.contains(index) {
                let video = videos[index]
                return try await press(action, candidates[index], until: deadline) {
                    video.current().map { (video.button, $0) }
                }
            }
            return try await press(action, candidates[index], until: deadline, current: apps[index - videos.count].current)
        }
    }

    /// Re-read the selected control before sending. Even an AX error may mean delivery, so only poll after that.
    static func press(_ action: Playback, _ player: Playback.Candidate, until deadline: ContinuousClock.Instant,
                              current: () -> (AXUIElement, Playback)?) async throws -> Outcome {
        let name = player.target.rawValue
        var actions: CFArray?
        guard let (button, now) = current(), now == player.offered,
            AXUIElementCopyActionNames(button, &actions) == .success,
            (actions as? [String])?.contains(kAXPressAction) == true,
            !ThisMac.strict || !ThisMac.refuses([kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                NamedElements.copy(button, $0) as? String
            }) else { return .explain("Cannot verify \(name)'s control; nothing pressed") }
        try ThisMac.checkFront()
        let state = action == .play ? "playing" : "paused"
        guard now == action else {
            print("\(name) is already \(state)")
            return .done
        }
        guard ContinuousClock.now < deadline else { return .explain("Player check timed out; nothing pressed") }
        _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        ThisMac.markInputSent()
        while ContinuousClock.now < deadline {
            if let (_, next) = current(), next != action {
                print("\(name) is \(state)")
                return .done
            }
            do { try await ThisMac.pause(0.015) } catch { break }
        }
        return .unconfirmed
    }
}

@MainActor
private struct MusicPlayer {
    let target: Playback.Target
    let process: NSRunningApplication

    static func running(_ requested: Playback.Target?) -> [Self] {
        var players: [Self] = []
        for target in [Playback.Target.music, .spotify] where requested == nil || requested == .either || requested == target {
            guard let id = target.bundle else { continue }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where !app.isTerminated {
                players.append(Self(target: target, process: app))
            }
        }
        return players
    }

    var candidate: Playback.Candidate {
        .init(target, current()?.1, focused: process.processIdentifier == ThisMac.expected)
    }

    /// Resolve from the PID, not a display name. Neither opening a menu nor activating the app is necessary.
    func current() -> (AXUIElement, Playback)? {
        let pid = process.processIdentifier
        guard !process.isTerminated, process.bundleIdentifier == target.bundle else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let control = target == .music ? transport(app) : menuControl(app)
        var owner: pid_t = 0
        guard let (button, offered) = control, AXUIElementGetPid(button, &owner) == .success, owner == pid,
            NamedElements.copy(button, kAXEnabledAttribute) as? Bool == true, !process.isTerminated,
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == target.bundle else { return nil }
        return (button, offered)
    }

    /// Music's menu can lag behind playback. The transport in its window updates immediately, even in the background.
    private func transport(_ app: AXUIElement) -> (AXUIElement, Playback)? {
        let copy = NamedElements.copy
        var nodes = copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let deadline = ContinuousClock.now + .milliseconds(200)
        for _ in 0..<300 {
            guard let node = nodes.popLast(), ContinuousClock.now < deadline else { return nil }
            switch copy(node, kAXRoleAttribute) as? String {
            case kAXButtonRole:
                guard copy(node, kAXIdentifierAttribute) as? String == "Music.miniPlayer.playbackTransportControl",
                    let offered = Playback.transport(copy(node, kAXDescriptionAttribute) as? String) else { continue }
                return (node, offered)
            case "AXWebArea", kAXScrollAreaRole, kAXTableRole, kAXOutlineRole, kAXListRole, kAXSheetRole: continue
            default: nodes += (copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
            }
        }
        return nil
    }

    private func menuControl(_ app: AXUIElement) -> (AXUIElement, Playback)? {
        let copy = NamedElements.copy
        func children(_ element: AXUIElement) -> [AXUIElement] {
            copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = NamedElements.element(copy(app, kAXMenuBarAttribute)),
            let item = children(bar).first(where: { copy($0, kAXTitleAttribute) as? String == "Playback" }),
            let menu = children(item).first else { return nil }
        var found: (AXUIElement, Playback)?
        for entry in children(menu) {
            guard let offered = Playback.transport(copy(entry, kAXTitleAttribute) as? String) else { continue }
            guard found == nil, copy(entry, kAXRoleAttribute) as? String == kAXMenuItemRole else { return nil }
            found = (entry, offered)
        }
        return found
    }
}
