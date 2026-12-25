import Foundation

/// Reads a picture's text again only where it differs from one already read, as when the mouse lights up a link. Every
/// pixel is compared. What is read anew is always a band as wide as the picture, of whole lines: a line level with any
/// change is never kept.
public enum PartialRead {
    public struct Plan: Equatable, Sendable {
        /// To be read anew, from the top.
        public var bands: [Framebuffer.Rect]
        /// The known lines with nothing changed level with them, each with the number of bands above it.
        var kept: [(line: OCRLine, after: Int)]
        let height: Int

        public static func == (one: Plan, other: Plan) -> Bool {
            one.bands == other.bands && one.height == other.height && one.kept.map(\.line) == other.kept.map(\.line)
        }

        public var rows: Int { bands.reduce(0) { $0 + $1.height } }
    }

    /// More than this many bands, or this share of the picture, is not worth it.
    static let most = 3
    static let share = 0.5

    /// Nil when all of it is to be read. `step`: pixels per point.
    public static func plan(_ old: Framebuffer, lines: [OCRLine], new: Framebuffer, step: Int) -> Plan? {
        guard old.width == new.width, old.height == new.height else { return nil }
        let step = max(1, step)
        let margin = 12 * step
        var spans = merged(changedRows(old, new).map { max(0, $0 - margin)..<min(new.height, $0 + 1 + margin) })
        // A band takes in every line it touches, which may bring it to further ones.
        var before: [Range<Int>]
        repeat {
            before = spans
            spans = merged(spans.map { span in
                lines.filter { touches($0, span) }.reduce(span) { span, line in
                    max(0, min(span.lowerBound, line.y))..<min(new.height, max(span.upperBound, line.y + line.h))
                }
            })
        } while spans != before
        let kept = lines.filter { line in !spans.contains { touches(line, $0) } }
        // Some room around the lines where there is any, up to the next line that stays.
        spans = merged(spans.map { span in
            let above = kept.map { $0.y + $0.h }.filter { $0 <= span.lowerBound }.max() ?? 0
            let below = kept.map(\.y).filter { $0 >= span.upperBound }.min() ?? new.height
            return max(0, above, span.lowerBound - margin)..<min(new.height, below, span.upperBound + margin)
        })
        let bands = spans.map { Framebuffer.Rect(x: 0, y: $0.lowerBound, width: new.width, height: $0.count) }
        guard bands.count <= most, Double(bands.reduce(0) { $0 + $1.height }) <= Double(new.height) * share else { return nil }
        return Plan(bands: bands, kept: kept.map { line in (line, spans.filter { $0.upperBound <= line.y }.count) },
                    height: new.height)
    }

    /// The kept lines with those read in each band, whose places count from the band's top. Nil when a band may have
    /// cut a line that was not known before: then all of it is to be read.
    public static func join(_ plan: Plan, read: [[OCRLine]]) -> [OCRLine]? {
        guard read.count == plan.bands.count else { return nil }
        for (band, lines) in zip(plan.bands, read) {
            let cut = lines.contains { line in
                (band.y > 0 && line.y <= 0) || (band.y + band.height < plan.height && line.y + line.h >= band.height)
            }
            if cut { return nil }
        }
        let moved = zip(plan.bands, read).map { band, lines in lines.map { shifted($0, by: band.y) } }
        var joined: [OCRLine] = []
        var next = 0
        for (line, after) in plan.kept {
            while next < after {
                joined += moved[next]
                next += 1
            }
            joined.append(line)
        }
        return joined + moved[next...].flatMap { $0 }
    }

    private static func merged(_ spans: [Range<Int>]) -> [Range<Int>] {
        spans.reduce(into: []) { found, span in
            if let last = found.last, span.lowerBound <= last.upperBound {
                found[found.count - 1] = min(last.lowerBound, span.lowerBound)..<max(last.upperBound, span.upperBound)
            } else {
                found.append(span)
            }
        }
    }

    private static func touches(_ line: OCRLine, _ span: Range<Int>) -> Bool {
        line.y < span.upperBound && line.y + line.h > span.lowerBound
    }

    private static func shifted(_ line: OCRLine, by rows: Int) -> OCRLine {
        var line = line
        line.y += rows
        for index in line.words.indices { line.words[index].y += rows }
        return line
    }

    private static func changedRows(_ old: Framebuffer, _ new: Framebuffer) -> [Int] {
        let bytes = old.width * MemoryLayout<UInt32>.stride
        return old.pixels.withUnsafeBytes { one in
            new.pixels.withUnsafeBytes { other in
                guard let one = one.baseAddress, let other = other.baseAddress, one != other else { return [] }
                return (0..<old.height).filter { memcmp(one + $0 * bytes, other + $0 * bytes, bytes) != 0 }
            }
        }
    }
}
