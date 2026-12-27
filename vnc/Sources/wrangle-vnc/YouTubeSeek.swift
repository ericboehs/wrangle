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

    static func seek(_ seconds: Int, absolute: Bool = false, play: Bool = false) async throws -> Int32 {
        let began = ContinuousClock.now
        guard !ThisMac.nativeMenu().open, let player = singlePlayer() else {
            WrangleVNC.output.err("No single YouTube video to seek in the browser windows; nothing pressed")
            return LocalBatch.unfound
        }
        guard let timeline = Timeline(player), let start = timeline.position() else {
            WrangleVNC.output.err("YouTube seek slider unavailable or an ad is playing; nothing pressed")
            return 1
        }
        try ThisMac.checkFront()
        if absolute && Double(seconds) > timeline.end {
            WrangleVNC.output.err("YouTube video is only \(Int(timeline.end)) seconds long; nothing pressed")
            return LocalBatch.unavailable
        }
        let plan = Seek(seconds: seconds, start: start, end: timeline.end, absolute: absolute)
        // Reserve a margin for the final read and the button state check. AX calls are synchronous.
        let deadline = began + plan.budget - .milliseconds(180)
        guard plan.feasible, ContinuousClock.now < deadline else {
            WrangleVNC.output.err("Too far to seek in time; nothing pressed")
            return LocalBatch.unfound
        }
        ThisMac.limitAccessibility(to: 0.1)
        defer { ThisMac.limitAccessibility(to: nil) }
        var position = start
        func uncertain() -> Int32 {
            WrangleVNC.output.err("YouTube seek not confirmed (\(start) → \(position)s). Do not try again.")
            return LocalBatch.unconfirmed
        }
        // Short bursts avoid waiting for a decoded frame for every five seconds. Never
        // overlap bursts: allow lagging updates to settle before accounting for lost steps.
        var corrected = false
        while !plan.reached(position) {
            let forward = position < plan.target
            guard !corrected, ContinuousClock.now < deadline else { return uncertain() }
            corrected = forward != (start < plan.target)
            let previous = position
            let action = forward ? kAXIncrementAction : kAXDecrementAction
            let count = corrected ? 1 : plan.burst(from: previous)
            guard (try? ThisMac.checkFront()) != nil else { return uncertain() }
            for _ in 0..<count {
                guard ContinuousClock.now < deadline,
                    AXUIElementPerformAction(timeline.slider, action as CFString) == .success else { return uncertain() }
            }
            let stall = min(deadline, ContinuousClock.now + .milliseconds(1600))
            var changed = ContinuousClock.now
            repeat {
                guard ContinuousClock.now < stall else { return uncertain() }
                guard let value = timeline.position() else { return uncertain() }
                if value != position { changed = .now }
                position = value
                let progress = forward ? value - previous : previous - value
                if plan.reached(value) || progress >= Double(count * 5 - 1) { break }
                if progress >= 3 && changed.duration(to: .now) >= .milliseconds(300) { break }
                try? await ThisMac.pause(0.012)
            } while true
            if plan.reached(position) && position != timeline.end {
                // A buffered update can be followed by another; verify before declaring success.
                try? await ThisMac.pause(0.09)
                guard let settled = timeline.position() else { return uncertain() }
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
