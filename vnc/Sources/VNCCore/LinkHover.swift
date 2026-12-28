import Foundation

/// A second Vision pass can move a word box even though not one letter moved.
/// Only the plain named-click path can use the original reading, and only for
/// an unchanged hit on a pinned link. A URL is not an element identifier.
public enum LinkHover {
    /// Shared by the copies of Close for just one glide. Once an old reading
    /// has been used, every later check must account for that reading too.
    public final class Pin {
        public let address: URL
        public var reused = false

        public init(_ address: URL) { self.address = address }

        public func accepts(_ old: ClickPlace, _ new: ClickPlace, element: Bool, now: URL?) -> Bool {
            guard address.absoluteString == now?.absoluteString else { return false }
            return !reused || LinkHover.same(old, new, element: element, address: address, now: now)
        }
    }

    /// `current`: what the found link says now, for one whose own markup is what the mouse hits, as in <a><div>2</div></a>.
    /// Without a pin there is no exception for a later reading, but the click may go on.
    public static func numberAddress(first: URL?, pin: Pin?, current: URL?) throws -> URL? {
        guard let first else { return nil }
        guard first.absoluteString == (pin?.address ?? current)?.absoluteString else { throw NamesDecline.changed }
        return pin?.address
    }

    public static func same(_ old: ClickPlace, _ new: ClickPlace, element: Bool, address: URL, now: URL?) -> Bool {
        element && old.role != nil && old.role == new.role && old.frame != nil && old.frame == new.frame
            && !FocusGuard.nonBlank(old.said).isEmpty && old.said == new.said && old.row == new.row
            && !address.absoluteString.isEmpty && address.absoluteString == now?.absoluteString
    }

    public static func safe(_ texts: [String], address: URL, strict: Bool) -> Bool {
        guard !strict, let decoded = address.absoluteString.removingPercentEncoding else { return false }
        return (texts + [texts.joined(separator: " "), decoded]).allSatisfy(SoundMatch.harmless)
    }

    /// Only repair uncertain geometry: fresh OCR must still read the requested
    /// words. A missing label, a risk or a different reading is not decoration.
    public static func canReuse(_ reason: NamesDecline, query: String, was: [OCRLine], now: [OCRLine],
                                address: URL, strict: Bool, box: CGRect, scale: Double, cropX: Int = 0,
                                before: Framebuffer, after: Framebuffer) -> Bool {
        reason == .unread && !was.isEmpty && VNCSays.places(query: query, in: now).contains {
            box.contains(CGPoint(x: $0.centerX + cropX, y: $0.centerY))
        }
            && safe(now.map(\.text) + was.map(\.text), address: address, strict: strict)
            && decoration(box, scale: scale, before: before, after: after)
    }

    /// Reject any ink outside the link, including the margins used only for OCR.
    /// Inside, accept a single thin horizontal stroke at the baseline, or the
    /// same glyphs recoloured on an unchanged flat ground. Never mask the box.
    static func decoration(_ box: CGRect, scale: Double, before: Framebuffer, after: Framebuffer) -> Bool {
        let area = box.integral
        guard before.width == after.width, before.height == after.height, scale >= 1,
            area.width >= 8 * scale, area.height >= 6 * scale,
            CGRect(x: 0, y: 0, width: before.width, height: before.height).contains(area) else { return false }
        let left = Int(area.minX), right = Int(area.maxX), top = Int(area.minY), bottom = Int(area.maxY)
        let width = before.width, ground = before.pixels[top * width + left]
        var stroke: [Int] = [], ink = 0, changed = 0
        var colours: [UInt32: UInt32] = [:]
        for y in 0..<before.height {
            let start = y * width
            let row = start..<start + width
            let old = before.pixels[row], new = after.pixels[row]
            if y < top || y >= bottom {
                guard old.elementsEqual(new) else { return false }
                continue
            }
            let inside = start + left..<start + right
            guard old[..<inside.lowerBound].elementsEqual(new[..<inside.lowerBound]),
                old[inside.upperBound...].elementsEqual(new[inside.upperBound...]) else { return false }
            if y >= bottom - max(1, (bottom - top) / 4),
                underline(old[inside], new[inside], ground: ground) || underline(new[inside], old[inside], ground: ground) {
                stroke.append(y)
                continue
            }
            for i in inside {
                guard (old[i] == ground) == (new[i] == ground) else { return false }
                if old[i] != ground { ink += 1 }
                if old[i] != new[i] {
                    guard colours[old[i], default: new[i]] == new[i] else { return false }
                    colours[old[i]] = new[i]
                    changed += 1
                }
            }
        }
        guard ink > 0, changed == 0 || changed == ink,
            colours.count * 2 <= ink, Set(colours.values).count == colours.count else { return false }
        if let first = stroke.first, let last = stroke.last {
            return last - first + 1 == stroke.count && stroke.count <= Int(ceil(scale))
        }
        return changed > 0
    }

    private static func underline(_ plain: ArraySlice<UInt32>, _ lined: ArraySlice<UInt32>, ground: UInt32) -> Bool {
        // Skip-ink leaves a small gap on either side of an unchanged descender.
        let added = plain.indices.filter { plain[$0] != lined[$0] }
        guard let first = added.first, let last = added.last, last - first + 1 >= lined.count * 9 / 10,
            added.count * 4 >= lined.count * 3,
            added.allSatisfy({ plain[$0] == ground && lined[$0] == lined[first] }) else { return false }
        for i in first...last where lined[i] == ground {
            let near = max(first, i - 2)...min(last, i + 2)
            guard plain[near].contains(where: { $0 != ground }) else { return false }
        }
        return true
    }
}
