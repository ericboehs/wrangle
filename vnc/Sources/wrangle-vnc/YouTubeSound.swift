import AppKit
import VNCCore

extension YouTube {
    @MainActor private struct SoundControls {
        let player: Player
        let button: AXUIElement
        let slider: AXUIElement?

        init?(_ player: Player) {
            guard let button = player.unique("mute", key: "AXButtonSearchKey") else { return nil }
            self.player = player
            self.button = button
            slider = player.unique("Volume", key: "AXSliderSearchKey")
        }

        func muted() -> Bool? {
            let copy = NamedElements.copy
            guard let live = player.unique("mute", key: "AXButtonSearchKey"), CFEqual(live, button),
                player.belongs(button, inMovie: true), copy(button, kAXRoleAttribute) as? String == kAXButtonRole,
                copy(button, kAXEnabledAttribute) as? Bool == true else { return nil }
            let title = copy(button, kAXTitleAttribute) as? String
            let label = copy(button, kAXDescriptionAttribute) as? String
            guard !ThisMac.strict || !ThisMac.refuses([title, label].compactMap { $0 }) else { return nil }
            return VideoSound.muted(title: title, description: label)
        }

        func level() -> Int? {
            let copy = NamedElements.copy
            guard let slider, let live = player.unique("Volume", key: "AXSliderSearchKey"), CFEqual(live, slider),
                player.belongs(slider, inMovie: true), copy(slider, kAXRoleAttribute) as? String == kAXSliderRole,
                copy(slider, kAXEnabledAttribute) as? Bool == true,
                copy(slider, kAXTitleAttribute) as? String == "Volume", copy(slider, kAXDescriptionAttribute) as? String == "Volume",
                !ThisMac.strict || !ThisMac.refuses(["Volume"]),
                copy(slider, kAXMinValueAttribute) as? Int == 0, copy(slider, kAXMaxValueAttribute) as? Int == 100,
                let level = copy(slider, kAXValueAttribute) as? Int, (0...100).contains(level) else { return nil }
            return level
        }

        func report(_ level: Int, unmuted: Bool = false) {
            let limit = level == 100 ? " (maximum)" : level == 0 ? " (minimum)" : ""
            print("YouTube volume \(level)%\(limit)\(unmuted ? "; unmuted" : "")")
        }
    }

    static func sound(_ request: VideoSound, named: Bool) async throws -> Int32 {
        guard !ThisMac.nativeMenu().open, let player = singlePlayer(named: named) else {
            WrangleVNC.output.err(named ? "Bring one YouTube video to the front; nothing pressed." : request.hint)
            return LocalBatch.unavailable
        }
        guard let controls = SoundControls(player), let muted = controls.muted() else {
            WrangleVNC.output.err("YouTube sound controls unavailable; nothing pressed.")
            return LocalBatch.unavailable
        }
        func uncertain() -> Int32 {
            WrangleVNC.output.err("YouTube sound change not confirmed. Do not try again.")
            return LocalBatch.unconfirmed
        }
        try ThisMac.checkFront()
        // YouTube retains the previous level while muted. Restore that level first, even if it was 100%.
        let change: VideoSound
        if case .volume(let points) = request, muted, points > 0 { change = .muted(false) }
        else { change = request }
        switch change {
        case .muted(let wanted):
            let state = wanted ? "muted" : "unmuted"
            guard wanted != muted else { print("YouTube is already \(state)"); return 0 }
            guard named || player.isFront else { WrangleVNC.output.err(request.hint); return LocalBatch.unavailable }
            guard AXUIElementPerformAction(controls.button, kAXPressAction as CFString) == .success else { return uncertain() }
            let deadline = ContinuousClock.now + .milliseconds(600)
            repeat {
                guard let now = controls.muted() else { return uncertain() }
                if now == wanted {
                    if !wanted, let level = controls.level() { controls.report(level, unmuted: true) }
                    else { print("YouTube is \(state)") }
                    return 0
                }
                try? await ThisMac.pause(0.015)
            } while ContinuousClock.now < deadline
            return uncertain()
        case .volume(let points):
            guard let slider = controls.slider, var level = controls.level() else {
                WrangleVNC.output.err("YouTube volume slider unavailable; nothing pressed")
                return LocalBatch.unavailable
            }
            if muted && points < 0 { print("YouTube is already muted"); return 0 }
            let action = points > 0 ? kAXIncrementAction : kAXDecrementAction
            let target = min(100, max(0, level + points))
            for _ in 0..<(abs(points) / 5) {
                if level == target { break }
                guard (try? ThisMac.checkFront()) != nil, named || player.isFront,
                    AXUIElementPerformAction(slider, action as CFString) == .success else { return uncertain() }
                let deadline = ContinuousClock.now + .milliseconds(400)
                var now = level
                repeat {
                    guard let value = controls.level() else { return uncertain() }
                    now = value
                    if now != level { break }
                    try? await ThisMac.pause(0.015)
                } while ContinuousClock.now < deadline
                guard now == min(100, max(0, level + (points > 0 ? 5 : -5))) else { return uncertain() }
                level = now
            }
            guard level == target, let quiet = controls.muted(), !quiet || level == 0 else { return uncertain() }
            controls.report(level)
            return 0
        }
    }
}
