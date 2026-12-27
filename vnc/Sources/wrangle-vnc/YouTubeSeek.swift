import AppKit
import VNCCore

extension YouTube {
    /// WebKit reports AXValue as settable even for ARIA sliders where setting it does not seek the video.
    /// Send only the slider's own actions, never keyboard events.
    @MainActor private struct Timeline {
        let player: Player
        let slider, movie: AXUIElement
        let end: Double

        init?(_ player: Player) {
            let copy = NamedElements.copy
            guard let slider = player.unique("Seek slider", key: "AXSliderSearchKey"), player.belongs(slider),
                let container = NamedElements.element(copy(slider, kAXParentAttribute)),
                let movie = NamedElements.element(copy(container, kAXParentAttribute)),
                let end = copy(slider, kAXMaxValueAttribute) as? Double, end > 0, end < Double(Int32.max)
            else { return nil }
            var actions: CFArray?
            guard AXUIElementCopyActionNames(slider, &actions) == .success,
                let names = actions as? [String], names.contains(kAXIncrementAction), names.contains(kAXDecrementAction),
                !ThisMac.strict || !ThisMac.refuses(["Seek slider"]) else { return nil }
            self.player = player
            self.slider = slider
            self.movie = movie
            self.end = end
        }

        /// Hover can reveal the controls. Check the hit on the exact slider after the mouse arrives.
        func jumpPoint(_ target: Double) -> (point: CGPoint, seconds: Double)? {
            guard player.focused, player.isFront, let frame = ThisMac.frame(of: slider),
                frame.width >= 200, frame.height > 0, frame.height < 60, end / frame.width <= 3 else { return nil }
            // The left edge can be covered. Land on the nearest verified part, then step back.
            for extra in stride(from: 0, through: target < 5 ? 15 : 0, by: 1) {
                let seconds = target + Double(extra)
                guard seconds < end else { return nil }
                let x = frame.minX + min(frame.width - 1, max(1, frame.width * seconds / end))
                for y in [frame.midY, frame.minY + 1, frame.maxY - 1] {
                    let point = CGPoint(x: x, y: y)
                    if let hit = ThisMac.hitElement(at: point), CFEqual(hit, slider) { return (point, seconds) }
                }
            }
            return nil
        }

        private static let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                         kAXEnabledAttribute, kAXMinValueAttribute, kAXMaxValueAttribute, kAXValueAttribute]

        /// Check the identity, ad state, range and address on every read, including between two actions.
        func position() -> Double? {
            let copy = NamedElements.copy
            var result: CFArray?
            guard let live = player.unique("Seek slider", key: "AXSliderSearchKey"), CFEqual(live, slider),
                let container = NamedElements.element(copy(slider, kAXParentAttribute)),
                let root = NamedElements.element(copy(container, kAXParentAttribute)), CFEqual(root, movie),
                player.isMovie(movie),
                player.belongs(slider),
                AXUIElementCopyMultipleAttributeValues(slider, Self.attributes as CFArray, [], &result) == .success,
                let values = result as? [AnyObject], values.count == Self.attributes.count,
                values[0] as? String == kAXSliderRole, values[1] as? String == "Seek slider",
                values[2] as? String == "Seek slider", values[3] as? Bool == true,
                values[4] as? Double == 0, values[5] as? Double == end,
                let value = values[6] as? Double, (0...end).contains(value),
                copy(player.page, kAXURLAttribute) as? URL == player.url else { return nil }
            return value
        }
    }

    static func seek(_ seconds: Int, named: Bool, absolute: Bool = false, play: Bool = false) async throws -> Int32 {
        guard !Seek.tooShort(seconds, absolute: absolute) else {
            WrangleVNC.output.err("Skip at least three seconds; YouTube moves in five-second steps.")
            return LocalBatch.unavailable
        }
        guard !ThisMac.nativeMenu().open, let player = singlePlayer(named: named) else {
            WrangleVNC.output.err("Bring one YouTube video to the front; nothing pressed.")
            return LocalBatch.unavailable
        }
        guard let timeline = Timeline(player), let start = timeline.position() else {
            WrangleVNC.output.err("YouTube seek slider unavailable or an ad is playing; nothing pressed")
            return LocalBatch.unavailable
        }
        try ThisMac.checkFront()
        if absolute && Double(seconds) > timeline.end {
            WrangleVNC.output.err("YouTube video is only \(Int(timeline.end)) seconds long; nothing pressed")
            return LocalBatch.unavailable
        }
        let plan = Seek(seconds: seconds, start: start, end: timeline.end, absolute: absolute)
        guard plan.feasible else {
            WrangleVNC.output.err("YouTube can move at most 20 minutes at a time; nothing pressed.")
            return LocalBatch.unavailable
        }
        guard play || abs(plan.target - start) >= 3 else {
            WrangleVNC.output.err("The target is under three seconds away; nothing pressed.")
            return LocalBatch.unavailable
        }
        // Watch for a moving maximum before sending even the first increment.
        try await ThisMac.pause(1.1)
        let playing = player.offered == .pause
        guard let checked = timeline.position(),
            let maximum = NamedElements.copy(timeline.slider, kAXMaxValueAttribute) as? Double,
            plan.stable(position: checked, maximum: maximum, playing: playing),
            player.current() == player.offered else {
            WrangleVNC.output.err("YouTube's timeline changed or is live; nothing pressed.")
            return LocalBatch.unavailable
        }
        let deadline = ContinuousClock.now + plan.budget
        ThisMac.limitAccessibility(to: 0.1)
        defer { ThisMac.limitAccessibility(to: nil) }
        var position = checked
        func uncertain() -> Int32 {
            WrangleVNC.output.err("YouTube seek not confirmed (\(start) → \(position)s). Do not try again.")
            return LocalBatch.unconfirmed
        }
        var home: CGPoint?
        if plan.jumps, let (point, landing) = timeline.jumpPoint(plan.target), abs(landing - checked) > 5 {
            home = CGEvent(source: nil)?.location
            var verified = false
            do {
                try await ThisMac.click(at: point, right: false, count: 1) {
                    guard let current = timeline.position(), (checked...checked + (playing ? 1 : 0)).contains(current),
                        player.isFront, !MacCursor.pressed, let live = ThisMac.frame(of: timeline.slider), live.contains(point),
                        abs((point.x - live.minX) * timeline.end / live.width - landing) <= 3,
                        let hit = ThisMac.hitElement(at: point), CFEqual(hit, timeline.slider)
                    else { throw VNCTransportError("The slider moved.") }
                    verified = true
                    return true
                }
            } catch {
                if verified { return uncertain() }
                // Nothing was pressed: up to five minutes the small steps do it as well.
                guard plan.steps <= 60 else {
                    WrangleVNC.output.err("Cannot verify YouTube’s seek slider at that point; nothing pressed.")
                    return LocalBatch.unavailable
                }
                ThisMac.leavePreview(home)
                home = nil
                guard let now = timeline.position(), (checked...checked + (playing ? 3 : 0)).contains(now) else { return uncertain() }
                position = now
            }
            if verified {
                repeat {
                    try? await ThisMac.pause(0.04)
                    guard let value = timeline.position(), ContinuousClock.now < deadline else { return uncertain() }
                    position = value
                    if abs(value - landing) <= 3 { break }
                    guard (checked...checked + (playing ? 2 : 0)).contains(value) else { return uncertain() }
                } while true
                try? await ThisMac.pause(0.09)
                guard let settled = timeline.position(), (position...position + (playing ? 1 : 0)).contains(settled)
                else { return uncertain() }
                position = settled
            }
        }
        // Read back each five-second step. Never steer back after an unexplained jump.
        var corrected = false
        while !plan.reached(position) {
            let forward = position < plan.target
            guard !corrected, ContinuousClock.now < deadline else { return uncertain() }
            corrected = forward != (start < plan.target)
            let previous = position
            let action = forward ? kAXIncrementAction : kAXDecrementAction
            guard (try? ThisMac.checkFront()) != nil, named || player.isFront,
                ContinuousClock.now < deadline,
                AXUIElementPerformAction(timeline.slider, action as CFString) == .success else { return uncertain() }
            // Leave WebKit a quiet interval to publish the new value before another full AX walk.
            let stall = min(deadline, ContinuousClock.now + .seconds(3))
            try? await ThisMac.pause(0.04)
            ThisMac.leavePreview(home)
            home = nil
            repeat {
                guard ContinuousClock.now < stall, let value = timeline.position() else { return uncertain() }
                position = value
                if plan.explains(value, from: previous, forward: forward, playing: playing) { break }
                guard (previous...previous + (playing ? 2 : 0)).contains(value) else { return uncertain() }
                try? await ThisMac.pause(0.25)
            } while true
            if plan.reached(position) && position != timeline.end {
                // A buffered update can be followed by another; verify before declaring success.
                try? await ThisMac.pause(0.09)
                guard let settled = timeline.position(),
                    (position...position + (playing ? 1 : 0)).contains(settled) else { return uncertain() }
                position = settled
                if plan.target == 0 && position <= 1 && player.offered == .pause { break }
            }
        }
        guard position == timeline.end || player.current() == player.offered else { return uncertain() }
        if play && player.offered == .play {
            guard case .done = try? await Players.press(.play, .init(.youtube, .play), until: deadline, current: {
                player.current().map { (player.button, $0) }
            }) else { return uncertain() }
        }
        print(plan.report(position))
        return 0
    }
}
