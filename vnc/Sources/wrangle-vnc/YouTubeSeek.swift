import AppKit
import VNCCore

extension YouTube {
    /// WebKit reports AXValue as settable even for ARIA sliders where setting it does not seek the video.
    /// Send only the slider's own actions, never keyboard events.
    @MainActor private struct Timeline {
        let player: Player
        let slider, movie: AXUIElement
        let end: Double
        let action: CFString

        init?(_ player: Player, forward: Bool) {
            let copy = NamedElements.copy
            guard let slider = Self.find(player.page), player.belongs(slider),
                let container = NamedElements.element(copy(slider, kAXParentAttribute)),
                let movie = NamedElements.element(copy(container, kAXParentAttribute)),
                let end = copy(slider, kAXMaxValueAttribute) as? Double, end > 0, end < Double(Int32.max)
            else { return nil }
            let action = forward ? kAXIncrementAction : kAXDecrementAction
            var actions: CFArray?
            guard AXUIElementCopyActionNames(slider, &actions) == .success,
                (actions as? [String])?.contains(action) == true,
                !ThisMac.strict || !ThisMac.refuses(["Seek slider"]) else { return nil }
            self.player = player
            self.slider = slider
            self.movie = movie
            self.end = end
            self.action = action as CFString
        }

        static func find(_ page: AXUIElement) -> AXUIElement? {
            let query: [String: Any] = ["AXSearchKey": "AXSliderSearchKey", "AXDirection": "AXDirectionNext",
                                        "AXSearchText": "Seek slider", "AXResultsLimit": 2]
            var result: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString,
                                                             query as CFDictionary, &result) == .success,
                let matches = result as? [AXUIElement], matches.count == 1 else { return nil }
            return matches[0]
        }

        private static let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                         kAXEnabledAttribute, kAXMinValueAttribute, kAXMaxValueAttribute, kAXValueAttribute]

        /// Check the identity, ad state, range and address on every read, including between two actions.
        func position() -> Double? {
            let copy = NamedElements.copy
            var result: CFArray?
            guard let live = Self.find(player.page), CFEqual(live, slider),
                let container = NamedElements.element(copy(slider, kAXParentAttribute)),
                let root = NamedElements.element(copy(container, kAXParentAttribute)), CFEqual(root, movie),
                copy(movie, "AXDOMIdentifier") as? String == "movie_player",
                let classes = copy(movie, "AXDOMClassList") as? [String], classes.contains("html5-video-player"),
                !classes.contains("ad-showing"), !classes.contains("ad-interrupting"),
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

    static func seek(_ seconds: Int) async throws -> Int32 {
        guard !ThisMac.nativeMenu().open, let player = singlePlayer() else {
            WrangleVNC.output.err("No single YouTube video to seek in the browser windows; nothing pressed")
            return LocalBatch.unfound
        }
        guard let timeline = Timeline(player, forward: seconds > 0), let start = timeline.position() else {
            WrangleVNC.output.err("YouTube seek slider unavailable or an ad is playing; nothing pressed")
            return 1
        }
        try ThisMac.checkFront()
        let plan = Seek(seconds: seconds, start: start, end: timeline.end)
        var position = start
        if plan.steps == 0 {
            print(plan.report(position))
            return 0
        }
        let began = ProcessInfo.processInfo.systemUptime
        func uncertain() -> Int32 {
            WrangleVNC.output.err("YouTube seek not confirmed (\(start) → \(position)s). Do not try again.")
            return LocalBatch.unconfirmed
        }
        // WebKit coalesces updates while buffering. An unchanged value is not a reason to repeat an
        // action, nor to wait for every intermediate frame. Read after each and wait only at the end.
        func read() -> Bool {
            guard let now = timeline.position(), seconds > 0 ? now >= position : now <= position else { return false }
            position = now
            return true
        }
        for _ in 0..<plan.steps {
            guard AXUIElementPerformAction(timeline.slider, timeline.action) == .success, read() else { return uncertain() }
            if plan.atLimit(position) { break }
        }
        let deadline = ContinuousClock.now + .milliseconds(800)
        while abs(position - plan.target) >= 5 || position == start {
            if ContinuousClock.now >= deadline { break }
            try? await ThisMac.pause(0.015)
            guard read() else { return uncertain() }
        }
        // At the end the button changes to Replay. The slider itself confirms the endpoint.
        guard position == timeline.end || player.current() == player.offered,
            plan.confirmed(position, elapsed: ProcessInfo.processInfo.systemUptime - began) else { return uncertain() }
        print(plan.report(position))
        return 0
    }
}
