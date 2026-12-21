import Foundation

/// A word inside an OCR line, in framebuffer pixels, used to label detector boxes when a line is
/// split into its items.
public struct OCRWord: Equatable, Sendable {
    public var text: String
    public var confidence: Double
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(text: String, confidence: Double, x: Int, y: Int, w: Int, h: Int) {
        self.text = text
        self.confidence = confidence
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
}

/// One line of text from Vision, with its word boxes.
public struct OCRLine: Equatable, Sendable {
    public var text: String
    public var confidence: Double
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int
    public var words: [OCRWord]

    public init(
        text: String, confidence: Double, x: Int, y: Int, w: Int, h: Int, words: [OCRWord] = []
    ) {
        self.text = text
        self.confidence = confidence
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.words = words
    }
}

/// Combines Apple Vision's OCR lines with boxes from the optional icon detector. Pure: no I/O, no
/// Vision, so the rule is unit-tested directly.
public enum HybridMerge {
    /// A line that overlaps two or more detector boxes is split into those boxes, each labelled
    /// with the words whose centres fall inside it (or `icon`); a line that does not is kept and
    /// drops the detector boxes it fully contains. Leftover detector boxes become `icon` refs.
    /// The result is unnumbered; call `ObservedText.numbered` to put it in reading order.
    public static func merge(lines: [OCRLine], detector: [DetectorBox]) -> [ObservedBox] {
        var refs: [ObservedBox] = []
        var consumed = [Bool](repeating: false, count: detector.count)

        for line in lines {
            let overlapping = detector.indices.filter {
                !consumed[$0] && overlaps(line: line, box: detector[$0])
            }
            if overlapping.count >= 2 {
                for index in overlapping {
                    consumed[index] = true
                    let box = detector[index]
                    let words = line.words.filter { contains(box: box, x: $0.centerX, y: $0.centerY) }
                    if words.isEmpty {
                        refs.append(
                            ObservedBox(
                                kind: .icon, text: "icon", confidence: box.score,
                                x: box.x, y: box.y, w: box.w, h: box.h))
                    } else {
                        refs.append(
                            ObservedBox(
                                kind: .text, text: words.map(\.text).joined(separator: " "),
                                confidence: line.confidence,
                                x: box.x, y: box.y, w: box.w, h: box.h))
                    }
                }
            } else {
                refs.append(
                    ObservedBox(
                        kind: .text, text: line.text, confidence: line.confidence,
                        x: line.x, y: line.y, w: line.w, h: line.h))
                for index in detector.indices where !consumed[index] {
                    if fullyContains(line: line, box: detector[index]) {
                        consumed[index] = true
                    }
                }
            }
        }

        for index in detector.indices where !consumed[index] {
            let box = detector[index]
            refs.append(
                ObservedBox(
                    kind: .icon, text: "icon", confidence: box.score,
                    x: box.x, y: box.y, w: box.w, h: box.h))
        }
        return refs
    }

    static func overlaps(line: OCRLine, box: DetectorBox) -> Bool {
        let intersectionWidth = min(line.x + line.w, box.x + box.w) - max(line.x, box.x)
        let intersectionHeight = min(line.y + line.h, box.y + box.h) - max(line.y, box.y)
        return intersectionWidth > 0 && intersectionHeight > 0
    }

    static func fullyContains(line: OCRLine, box: DetectorBox) -> Bool {
        box.x >= line.x && box.y >= line.y
            && box.x + box.w <= line.x + line.w && box.y + box.h <= line.y + line.h
    }

    static func contains(box: DetectorBox, x: Int, y: Int) -> Bool {
        x >= box.x && x < box.x + box.w && y >= box.y && y < box.y + box.h
    }
}
