import Foundation

/// Picks the refs worth printing after an input action: the ones whose text is new or changed
/// since the previous observe, plus the ones near the input point, capped with changed refs
/// first. Pure, so the selection can be unit-tested without a framebuffer or a VNC server.
public enum BriefRefs {
    public static let defaultRadiusFraction = 0.12
    public static let defaultMatchDistanceFraction = 0.05
    public static let defaultCap = 40

    public struct Selection: Equatable, Sendable {
        public var refs: [ObservedBox]
        public var changed: Int
        public var near: Int

        public init(refs: [ObservedBox], changed: Int, near: Int) {
            self.refs = refs
            self.changed = changed
            self.near = near
        }
    }

    private static func overlaps(_ a: ObservedBox, _ b: ObservedBox) -> Bool {
        let ax2 = a.x + a.w
        let ay2 = a.y + a.h
        let bx2 = b.x + b.w
        let by2 = b.y + b.h
        return a.x < bx2 && b.x < ax2 && a.y < by2 && b.y < ay2
    }

    private static func distance(fromX x: Int, y: Int, to box: ObservedBox) -> Double {
        let dx: Double
        if x < box.x {
            dx = Double(box.x - x)
        } else if x > box.x + box.w {
            dx = Double(x - (box.x + box.w))
        } else {
            dx = 0
        }
        let dy: Double
        if y < box.y {
            dy = Double(box.y - y)
        } else if y > box.y + box.h {
            dy = Double(y - (box.y + box.h))
        } else {
            dy = 0
        }
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Returns nil when there is no previous state (the caller falls back to the full list).
    /// A ref is changed when no unmatched previous ref of the same kind has the same normalized
    /// text (for text refs) and overlaps or sits nearby; icons are matched by position only, so
    /// an icon counts as changed only when it is new. Near refs are within `radiusFraction` of
    /// the screen width of the input point, measured to the box edge. The selection keeps at
    /// most `cap` refs, changed first (in ref order), then near refs nearest first.
    public static func select(
        current: [ObservedBox],
        previous: [ObservedBox]?,
        pointer: (x: Int, y: Int)?,
        width: Int,
        radiusFraction: Double = defaultRadiusFraction,
        cap: Int = defaultCap
    ) -> Selection? {
        guard let previous else { return nil }
        let screenWidth = max(1, width)
        let matchDistance = max(24.0, Double(screenWidth) * defaultMatchDistanceFraction)

        var unmatchedPrevious = Set(previous.indices)
        var changedRefs = Set<Int>()
        for box in current {
            let normalized = RefResolver.normalizeText(box.text)
            var bestIndex: Int?
            var bestDistance = Double.infinity
            for index in unmatchedPrevious {
                let candidate = previous[index]
                guard candidate.kind == box.kind else { continue }
                if box.kind == .text, RefResolver.normalizeText(candidate.text) != normalized {
                    continue
                }
                let dx = Double(box.centerX - candidate.centerX)
                let dy = Double(box.centerY - candidate.centerY)
                let centerDistance = (dx * dx + dy * dy).squareRoot()
                guard overlaps(box, candidate) || centerDistance <= matchDistance else { continue }
                if centerDistance < bestDistance {
                    bestDistance = centerDistance
                    bestIndex = index
                }
            }
            if let bestIndex {
                unmatchedPrevious.remove(bestIndex)
            } else {
                changedRefs.insert(box.ref)
            }
        }

        var nearDistances: [Int: Double] = [:]
        if let pointer {
            let radius = Double(screenWidth) * radiusFraction
            for box in current {
                let distance = distance(fromX: pointer.x, y: pointer.y, to: box)
                if distance <= radius { nearDistances[box.ref] = distance }
            }
        }

        let changed = current.filter { changedRefs.contains($0.ref) }
        let nearOnly = current
            .filter { !changedRefs.contains($0.ref) && nearDistances[$0.ref] != nil }
            .sorted { lhs, rhs in
                let left = nearDistances[lhs.ref] ?? .infinity
                let right = nearDistances[rhs.ref] ?? .infinity
                if left != right { return left < right }
                return lhs.ref < rhs.ref
            }

        let limit = max(0, cap)
        let chosenChanged = Array(changed.prefix(limit))
        let remaining = max(0, limit - chosenChanged.count)
        let chosenNear = Array(nearOnly.prefix(remaining))
        let chosenRefs = Set(chosenChanged.map(\.ref)).union(chosenNear.map(\.ref))
        let ordered = current.filter { chosenRefs.contains($0.ref) }
        return Selection(refs: ordered, changed: chosenChanged.count, near: chosenNear.count)
    }
}
