import Foundation

/// One place on the screen whose OCR text matches a `says` query. The box is the matched words
/// (or the whole line for an exact line match), in framebuffer pixels.
public struct VNCSaysMatch: Equatable, Sendable {
    public var text: String
    public var exact: Bool
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int
    public var lineX: Int
    public var lineY: Int
    public var lineW: Int
    public var lineH: Int

    public init(
        text: String, exact: Bool, x: Int, y: Int, w: Int, h: Int,
        lineX: Int, lineY: Int, lineW: Int, lineH: Int
    ) {
        self.text = text
        self.exact = exact
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.lineX = lineX
        self.lineY = lineY
        self.lineW = lineW
        self.lineH = lineH
    }

    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
}

public enum VNCSaysDecision: Equatable, Sendable {
    case found(VNCSaysMatch)
    case ambiguous([VNCSaysMatch])
    case none
}

/// Finds text named by a `says` step on the current OCR lines. Pure: no Vision or screen access,
/// so matching and choosing are unit-tested directly.
public enum VNCSays {
    /// How long a batch keeps looking for a menu that may still be opening.
    public static let retrySeconds: Double = 2.0
    /// How long it waits for something new when the only match was there before the previous step.
    public static let staleSeconds: Double = 1.0

    /// Lowercased, whitespace collapsed, and trailing `…` or `...` ignored on both sides.
    public static func normalize(_ text: String) -> String {
        var result = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while result.hasSuffix("…") || result.hasSuffix("...") {
            if result.hasSuffix("…") {
                result.removeLast()
            } else {
                result.removeLast(3)
            }
            result = result.trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    /// All matches for `query` in reading order: an exact line match first (whole line box), or
    /// every whole-word occurrence inside a line (the union of those word boxes).
    public static func matches(query: String, in lines: [OCRLine]) -> [VNCSaysMatch] {
        let wanted = normalize(query)
        guard !wanted.isEmpty else { return [] }
        let queryTokens = wanted.split(separator: " ").map(String.init)
        var found: [VNCSaysMatch] = []
        for line in lines {
            let lineText = normalize(line.text)
            if lineText == wanted {
                found.append(
                    VNCSaysMatch(
                        text: line.text, exact: true, x: line.x, y: line.y, w: line.w, h: line.h,
                        lineX: line.x, lineY: line.y, lineW: line.w, lineH: line.h))
                continue
            }
            // An ellipsis can sit inside a line too: a menu reads as "Save As... Shift+Ctrl+S".
            let lineTokens = lineText.split(separator: " ").map { (token: Substring) in
                normalize(String(token))
            }
            guard lineTokens.count >= queryTokens.count else { continue }
            let wordBoxes = tokenWordBoxes(line: line)
            let lastStart = lineTokens.count - queryTokens.count
            for start in 0...lastStart {
                let end = start + queryTokens.count
                if Array(lineTokens[start..<end]) != queryTokens { continue }
                let boxes = Array(wordBoxes[start..<end])
                let box = boxes.contains { $0.isEmpty }
                    ? estimatedBox(tokens: start..<end, line: line)
                    : unionBox(boxes.flatMap { $0 }, line: line)
                found.append(
                    VNCSaysMatch(
                        text: line.text, exact: false, x: box.x, y: box.y, w: box.w, h: box.h,
                        lineX: line.x, lineY: line.y, lineW: line.w, lineH: line.h))
            }
        }
        return found
    }

    /// Chooses one match from current and previous-screen OCR. One match wins; with several, only
    /// a single match that is new or changed since the previous screen wins. Otherwise it stops.
    public static func choose(
        query: String, current: [OCRLine], previous: [OCRLine]
    ) -> VNCSaysDecision {
        let found = matches(query: query, in: current)
        guard !found.isEmpty else { return .none }
        let old = matches(query: query, in: previous)
        return choose(matches: found, previous: old)
    }

    public static func choose(
        matches found: [VNCSaysMatch], previous old: [VNCSaysMatch]
    ) -> VNCSaysDecision {
        if found.isEmpty { return .none }
        if found.count == 1 { return .found(found[0]) }
        let fresh = found.filter { match in
            !old.contains { samePlace($0, match) }
        }
        // Among what just appeared, the item "Copy" beats "Copy Special", whatever was there before.
        let pool = fresh.isEmpty ? found : fresh
        if pool.count == 1 { return .found(pool[0]) }
        let exact = pool.filter { $0.exact }
        if exact.count == 1 { return .found(exact[0]) }
        return .ambiguous(exact.isEmpty ? pool : exact)
    }

    static func samePlace(_ a: VNCSaysMatch, _ b: VNCSaysMatch) -> Bool {
        normalize(a.text) == normalize(b.text) && overlaps(a, b)
    }

    static func overlaps(_ a: VNCSaysMatch, _ b: VNCSaysMatch) -> Bool {
        let left = max(a.x, b.x)
        let top = max(a.y, b.y)
        let right = min(a.x + a.w, b.x + b.w)
        let bottom = min(a.y + a.h, b.y + b.h)
        return right > left && bottom > top
    }

    /// Maps each whitespace-separated token in the line text to the OCR word boxes inside it.
    /// Vision splits punctuation like `Ctrl+S` into separate words, so a token can hold several.
    static func tokenWordBoxes(line: OCRLine) -> [[OCRWord]] {
        let tokens = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
        var boxes = Array(repeating: [OCRWord](), count: tokens.count)
        var wordIndex = 0
        for (tokenIndex, token) in tokens.enumerated() {
            let lowered = token.lowercased()
            while wordIndex < line.words.count {
                let word = line.words[wordIndex]
                let wordText = word.text.lowercased()
                if !wordText.isEmpty && lowered.contains(wordText) {
                    boxes[tokenIndex].append(word)
                    wordIndex += 1
                } else {
                    break
                }
            }
        }
        return boxes
    }

    /// Where words should be when OCR gave no box for one of them: their share of the line by letters.
    /// The middle of the line could be another menu.
    static func estimatedBox(
        tokens: Range<Int>, line: OCRLine
    ) -> (x: Int, y: Int, w: Int, h: Int) {
        let words = line.text.split(whereSeparator: \.isWhitespace)
        let total = max(1, words.reduce(0) { $0 + $1.count } + words.count - 1)
        let before = words[..<tokens.lowerBound].reduce(0) { $0 + $1.count + 1 }
        let inside = words[tokens].reduce(0) { $0 + $1.count } + tokens.count - 1
        let left = line.x + line.w * before / total
        return (left, line.y, max(1, line.w * inside / total), line.h)
    }

    static func unionBox(_ words: [OCRWord], line: OCRLine) -> (x: Int, y: Int, w: Int, h: Int) {
        guard let first = words.first else {
            return (line.x, line.y, line.w, line.h)
        }
        var minX = first.x
        var minY = first.y
        var maxX = first.x + first.w
        var maxY = first.y + first.h
        for word in words.dropFirst() {
            minX = min(minX, word.x)
            minY = min(minY, word.y)
            maxX = max(maxX, word.x + word.w)
            maxY = max(maxY, word.y + word.h)
        }
        return (minX, minY, maxX - minX, maxY - minY)
    }
}
