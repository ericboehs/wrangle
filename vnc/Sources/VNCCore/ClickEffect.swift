import Foundation

/// Whether a click did anything that can be seen. `wrangle do` says so when it did not: a click that was
/// sent to the wrong place, or to something that does nothing, looks the same as a good one otherwise.
public enum ClickEffect {
    public static func resultDelay(effect: Bool?) -> Double {
        effect == true ? 0.15 : 0.4
    }

    /// How long a click may take to show something, and how often to look.
    static let patience = Duration.seconds(1)
    static let interval = Duration.milliseconds(50)

    public static func remaining(since first: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> Duration {
        let wait = Duration.milliseconds(100)
        guard let first else { return wait }
        return max(.zero, wait - first.duration(to: now))
    }

    /// Clicks and watches. True when something changed, false when nothing did, and nil when the screen was
    /// already moving by itself (a film, an animation), so that nothing can be said.
    ///
    /// The pointer must be there already: what lights up under it is not the click's doing. `first`: a picture from then,
    /// and when it was taken, to compare the first look with.
    public static func watch(
        x: Int, y: Int, scale: Int = 1, ignoringTop: Int = 0, first: (picture: Framebuffer, at: ContinuousClock.Instant)? = nil,
        look: () async throws -> Framebuffer,
        click: () async throws -> Void,
        elsewhere: () -> Bool = { false },
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Bool? {
        func differ(_ before: Framebuffer, _ after: Framebuffer) -> Bool {
            changed(before: before, after: after, x: x, y: y, scale: scale, ignoringTop: ignoringTop)
        }
        var before: Framebuffer
        if let first { before = first.picture } else { before = try await look() }
        var steady = false
        for attempt in 0..<4 where !steady {
            try await Task.sleep(for: remaining(since: attempt == 0 ? first?.at : nil))
            let next = try await look()
            steady = !differ(before, next)
            before = next
        }
        try await click()
        guard steady else { return nil }
        return try await reaction(to: before, look: look, elsewhere: elsewhere, differ: differ)
    }

    /// The same, for a click that takes its own last picture right before the button: with the one before it, that tells
    /// whether the screen stood still. `click` gives nil when it took none.
    public static func watchFromLastLook(
        x: Int, y: Int, scale: Int = 1, ignoringTop: Int = 0,
        look: () async throws -> Framebuffer,
        click: () async throws -> (picture: Framebuffer, previous: Framebuffer)?,
        elsewhere: () -> Bool = { false },
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Bool? {
        func differ(_ before: Framebuffer, _ after: Framebuffer) -> Bool {
            changed(before: before, after: after, x: x, y: y, scale: scale, ignoringTop: ignoringTop)
        }
        let last = try await click()
        guard let last, !differ(last.previous, last.picture) else { return nil }
        return try await reaction(to: last.picture, look: look, elsewhere: elsewhere, differ: differ)
    }

    /// A single fresh baseline cannot establish that the page was still.
    /// A difference could be a film or clock. Only report no visible change
    /// when every sample for the full patience interval matched the baseline.
    public static func watchOnce(before: Framebuffer, x: Int, y: Int, scale: Int, ignoringTop: Int,
                                 look: () async throws -> Framebuffer, click: () async throws -> Void,
                                 elsewhere: () -> Bool, isolation: isolated (any Actor)? = #isolation) async throws -> Bool? {
        try await click()
        let difference = try await reaction(to: before, look: look, elsewhere: elsewhere) {
            changed(before: $0, after: $1, x: x, y: y, scale: scale, ignoringTop: ignoringTop)
        }
        return difference ? nil : false
    }

    private static func reaction(
        to before: Framebuffer, look: () async throws -> Framebuffer, elsewhere: () -> Bool,
        differ: (Framebuffer, Framebuffer) -> Bool, isolation: isolated (any Actor)? = #isolation
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + patience
        repeat {
            try await Task.sleep(for: interval)
            if elsewhere() { return true }
            if differ(before, try await look()) { return true }
        } while ContinuousClock.now < deadline
        return false
    }

    /// One flat colour all over the box, or no box in the picture: whatever is meant to be there does not show. Accessibility
    /// does not tell of a cover that has no element of its own.
    public static func isBlank(_ box: CGRect, in frame: Framebuffer) -> Bool {
        guard !box.isNull, let rect = Framebuffer.Rect(
            x: Int(box.minX) + 2, y: Int(box.minY) + 2, width: Int(box.width) - 4, height: Int(box.height) - 4
        ).clipped(width: frame.width, height: frame.height) else { return true }
        let first = frame.pixels[rect.y * frame.width + rect.x]
        return (rect.y..<(rect.y + rect.height)).allSatisfy { row in
            let start = row * frame.width + rect.x
            return !frame.pixels[start..<(start + rect.width)].contains { differs($0, first) }
        }
    }

    /// Near the click any change counts: a tick in a box, a cursor in a field. Further away something as
    /// narrow as a blinking cursor does not, nor does the menu bar with its clock, unless the click was there.
    public static func changed(
        before: Framebuffer, after: Framebuffer, x: Int, y: Int, scale: Int = 1, ignoringTop: Int = 0
    ) -> Bool {
        guard before.width == after.width, before.height == after.height else { return true }
        let near = 60 * scale
        let top = y < ignoringTop ? 0 : ignoringTop
        var close = 0
        var left = Int.max
        var right = Int.min
        return before.pixels.withUnsafeBufferPointer { old in
            after.pixels.withUnsafeBufferPointer { new in
                for row in stride(from: top, to: before.height, by: scale) {
                    let start = row * before.width
                    for column in stride(from: 0, to: before.width, by: scale)
                    where old[start + column] != new[start + column]
                        && differs(old[start + column], new[start + column])
                    {
                        if abs(column - x) <= near, abs(row - y) <= near {
                            close += 1
                            if close >= 3 { return true }
                        } else {
                            left = min(left, column)
                            right = max(right, column)
                            if right - left > 4 * scale { return true }
                        }
                    }
                }
                return false
            }
        }
    }

    /// Whether anything wider than a blinking cursor changed outside `box` and the ring or shadow a control draws around it.
    public static func changed(before: Framebuffer, after: Framebuffer, outside box: CGRect, margin: CGFloat = 8) -> Bool {
        guard before.width == after.width, before.height == after.height else { return true }
        let own = box.insetBy(dx: -margin, dy: -margin)
        var left = Int.max
        var right = Int.min
        return before.pixels.withUnsafeBufferPointer { old in
            after.pixels.withUnsafeBufferPointer { new in
                for row in 0..<before.height {
                    let start = row * before.width
                    for column in 0..<before.width
                    where old[start + column] != new[start + column] && differs(old[start + column], new[start + column])
                        && !own.contains(CGPoint(x: column, y: row))
                    {
                        left = min(left, column)
                        right = max(right, column)
                        if right - left > 4 { return true }
                    }
                }
                return false
            }
        }
    }

    public enum Strip: Sendable {
        /// As it was read, at the first look.
        case same
        /// As it was read, but only after a wait: every other check has to be made again.
        case returned
        /// The latest picture, which still needs the ordinary text checks.
        case unread(Framebuffer)

        public var isSame: Bool { if case .same = self { true } else { false } }
        public var hasReturned: Bool { if case .returned = self { true } else { false } }
        public var toRead: Framebuffer? { if case .unread(let picture) = self { picture } else { nil } }
    }

    /// Give a fading caret time to return to an already read picture. Never ignore a thin change, and wait for
    /// nothing wider than a caret (`width` pixels): words that swap back and forth are no caret.
    public static func strip(_ strip: Framebuffer, known: Framebuffer, first: Framebuffer, width: Int,
                             patience: Duration = .milliseconds(600), capture: () async throws -> Framebuffer,
                             isolation: isolated (any Actor)? = #isolation) async throws -> Strip {
        let deadline = ContinuousClock.now + patience
        var current = strip
        var waited = false
        while !alike(current, known) {
            if current.width == first.width, current.height == first.height, current.pixels == first.pixels { break }
            let next = ContinuousClock.now + .milliseconds(40)
            guard next <= deadline, changedWidth(current, known) <= width || changedWidth(current, first) <= width
            else { return .unread(current) }
            try await Task.sleep(until: next, clock: .continuous)
            waited = true
            current = try await capture()
        }
        return waited ? .returned : .same
    }

    /// From the leftmost to the rightmost changed pixel.
    static func changedWidth(_ one: Framebuffer, _ other: Framebuffer) -> Int {
        guard one.width == other.width, one.height == other.height, one.width > 0 else { return .max }
        return differences(one, other)?.width ?? 0
    }

    /// The smallest box containing *every* pixel that fails `alike`. No box for incomparable pictures.
    public static func differences(_ one: Framebuffer, _ other: Framebuffer) -> Framebuffer.Rect? {
        guard one.width == other.width, one.height == other.height, one.width > 0 else { return nil }
        var (left, right, top, bottom) = (Int.max, -1, Int.max, -1)
        for index in one.pixels.indices where one.pixels[index] != other.pixels[index]
            && differs(one.pixels[index], other.pixels[index]) {
            left = min(left, index % one.width)
            right = max(right, index % one.width)
            top = min(top, index / one.width)
            bottom = index / one.width
        }
        guard right >= 0 else { return nil }
        return .init(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    public static func reuse(_ ink: Framebuffer, in frame: Framebuffer, strip: Framebuffer.Rect) -> Bool {
        alike(ink, frame.cropped(to: strip))
    }

    /// Whether two pictures of the same place look the same.
    public static func alike(_ one: Framebuffer, _ other: Framebuffer) -> Bool {
        guard one.width == other.width, one.height == other.height else { return false }
        return one.pixels.withUnsafeBufferPointer { old in
            other.pixels.withUnsafeBufferPointer { new in
                !old.indices.contains { old[$0] != new[$0] && differs(old[$0], new[$0]) }
            }
        }
    }

    private static func differs(_ a: UInt32, _ b: UInt32) -> Bool {
        // Typed and in steps: as one expression, Swift 6.3 and older give up type-checking it.
        let shifts: [UInt32] = [16, 8, 0]
        return shifts.contains { (shift: UInt32) -> Bool in
            let was = Int((a >> shift) & 0xFF)
            let now = Int((b >> shift) & 0xFF)
            return abs(was - now) > 8
        }
    }
}
