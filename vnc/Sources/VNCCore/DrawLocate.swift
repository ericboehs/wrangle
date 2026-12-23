import CoreGraphics
import Foundation

/// `this-mac --locate`: where text the agent names is on the screen, in screen points, for a drawing that shows
/// it to the user. Pure, so the choice and the Retina mapping are unit-tested directly.
public enum DrawLocate {
    public struct Found: Equatable, Sendable {
        public var x, y, w, h: Double
        /// How many places read the same: the drawing marks the first, and the agent is told.
        public var count: Int

        public init(x: Double, y: Double, w: Double, h: Double, count: Int) {
            (self.x, self.y, self.w, self.h, self.count) = (x, y, w, h, count)
        }
    }

    /// The first exact line match, else the first match in reading order; nil when nothing reads so.
    /// Pixels are divided by `scale` (2 on Retina) and moved by the display's top-left corner in points.
    public static func find(_ query: String, in lines: [OCRLine], scale: Double, origin: CGPoint) -> Found? {
        let found = VNCSays.matches(query: query, in: lines)
        guard let best = found.first(where: \.exact) ?? found.first else { return nil }
        let scale = max(1, scale)
        return Found(x: origin.x + Double(best.x) / scale, y: origin.y + Double(best.y) / scale,
                     w: Double(best.w) / scale, h: Double(best.h) / scale, count: found.count)
    }

    /// One line of JSON: the display in points, and for each query its box or null.
    public static func report(display: CGRect, found: [Found?]) -> String {
        func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        let boxes: [Any] = found.map { box in
            guard let box else { return NSNull() }
            return ["x": rounded(box.x), "y": rounded(box.y), "w": rounded(box.w), "h": rounded(box.h), "count": box.count]
        }
        let object: [String: Any] = [
            "display": [rounded(display.minX), rounded(display.minY), rounded(display.size.width), rounded(display.size.height)],
            "found": boxes,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The queries from `--locate`: a JSON array of up to `limit` short strings.
    public static func queries(_ json: String, limit: Int = 8) -> [String]? {
        guard let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String],
              list.count <= limit, list.allSatisfy({ !$0.isEmpty && $0.count <= 120 })
        else { return nil }
        return list
    }
}
