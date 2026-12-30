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

    private static let numbers = Dictionary(uniqueKeysWithValues:
        "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty"
            .split(separator: " ").enumerated().map { (String($0.element), String($0.offset)) })

    static func digit(_ token: String) -> String { numbers[token] ?? token }

    static func hasNumber(_ tokens: [String]) -> Bool {
        tokens.contains { numbers[$0] != nil || (Int($0).map { (0...20).contains($0) } ?? false) }
    }

    /// All matches for `query` in reading order: an exact line match first (whole line box), or
    /// every whole-word occurrence inside a line (the union of those word boxes).
    public static func matches(query: String, in lines: [OCRLine]) -> [VNCSaysMatch] {
        let wanted = normalize(query)
        guard !wanted.isEmpty else { return [] }
        let tokens = wanted.split(separator: " ").map(String.init)
        return matches(tokens, in: lines, fold: false)
    }

    private static func matches(_ queryTokens: [String], in lines: [OCRLine], fold: Bool) -> [VNCSaysMatch] {
        let wanted = queryTokens.joined(separator: " ")
        var found: [VNCSaysMatch] = []
        for line in lines {
            let lineText = normalize(line.text)
            if lineText == wanted || (fold && lineText.split(separator: " ").map { digit(String($0)) } == queryTokens) {
                found.append(
                    VNCSaysMatch(
                        text: line.text, exact: true, x: line.x, y: line.y, w: line.w, h: line.h,
                        lineX: line.x, lineY: line.y, lineW: line.w, lineH: line.h))
                continue
            }
            // An ellipsis can sit inside a line too: a menu reads as "Save As... Shift+Ctrl+S".
            let lineTokens = lineText.split(separator: " ").map { (token: Substring) in
                let word = normalize(String(token))
                return fold ? digit(word) : word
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

    // MARK: Which of several

    /// Every place a click by words may mean, numbered from 1 in the order a person counts them: rows from the top,
    /// each from the left. A title wrapped over lines counts as one place, on its first line. Only when no place reads
    /// exactly so does the punctuation around words stop counting ("chip" for "chip,").
    public static func places(query: String, in lines: [OCRLine]) -> [VNCSaysMatch] {
        let found = matches(query: query, in: lines) + wrapped(query: query, in: lines)
        if !found.isEmpty { return ordered(found) }
        let (plain, bare) = (TextSelection.bare(query), lines.map(TextSelection.bare))
        let literal = matches(query: plain, in: bare) + wrapped(query: plain, in: bare)
        if !literal.isEmpty { return ordered(literal) }
        let tokens = normalize(plain).split(separator: " ").map(String.init)
        guard hasNumber(tokens) else { return [] }
        let folded = matches(tokens.map(digit), in: bare, fold: true)
        // Never turn an ambiguous click into a unique one by dropping just the unsafe label.
        guard !folded.contains(where: { NamedTree.unsaid(query, in: [$0.text], strict: false) != nil }) else { return [] }
        return ordered(folded)
    }

    /// A list can draw a timestamp and a preview in separate boxes. Count the pair alongside all ordinary
    /// matches, but only for two whole boxes, immediate neighbours confirmed to belong to a single row. Anchor
    /// the click on the first, not on the gap. Keep both original lines for the risk and row checks.
    public static func adjacent(_ query: String, in lines: [OCRLine], sameRow: (OCRLine, OCRLine) -> Bool) -> [OCRLine] {
        let wanted = normalize(query)
        guard wanted.contains(" ") else { return [] }
        func follows(_ right: OCRLine, _ left: OCRLine) -> Bool {
            let gap = right.x - left.x - left.w
            return gap >= 0 && gap <= left.h && right.h > 0 && right.w > 0 && left.h > 0 && left.w > 0
                && abs(left.y * 2 + left.h - right.y * 2 - right.h) <= min(left.h, right.h) / 2
        }
        // Another box on the row close to the pair may be the rest of the label: "Delete", "all", "forever".
        func more(_ box: OCRLine, _ left: OCRLine, _ right: OCRLine) -> Bool {
            guard box != left, box != right else { return false }
            let level = [left, right].contains { side in
                (min(box.y + box.h, side.y + side.h) - max(box.y, side.y)) * 4 >= min(box.h, side.h)
            }
            return level && max(box.x - right.x - right.w, left.x - box.x - box.w) <= 2 * max(left.h, right.h)
        }
        return lines.compactMap { left in
            let prefix = normalize(left.text) + " "
            guard wanted.hasPrefix(prefix), left.h > 0, left.w > 0 else { return nil }
            let neighbours = lines.filter { follows($0, left) }
            guard neighbours.count == 1, let right = neighbours.first, prefix + normalize(right.text) == wanted,
                !lines.contains(where: { more($0, left, right) }),
                sameRow(left, right) else { return nil }
            return OCRLine(text: left.text + " " + right.text, confidence: min(left.confidence, right.confidence),
                           x: left.x, y: left.y, w: left.w, h: left.h)
        }
    }

    /// `number`: 1 is the first, -1 the last. Nil when there are not that many.
    public static func pick(_ number: Int, of places: [VNCSaysMatch]) -> VNCSaysMatch? {
        let index = number < 0 ? places.count + number : number - 1
        return places.indices.contains(index) ? places[index] : nil
    }

    static func ordered(_ matches: [VNCSaysMatch]) -> [VNCSaysMatch] {
        var rows: [[VNCSaysMatch]] = []
        for match in matches.sorted(by: { ($0.centerY, $0.x) < ($1.centerY, $1.x) }) {
            // OCR puts texts of one row a few pixels apart.
            if let first = rows.last?.first, match.centerY - first.centerY <= max(1, min(first.h, match.h) / 2) {
                rows[rows.count - 1].append(match)
            } else {
                rows.append([match])
            }
        }
        return rows.flatMap { $0.sorted { $0.x < $1.x } }
    }

    /// Words that run on from the end of one line to the start of the lines right below it, as a long title does.
    /// Four words or more, two of them on the first line: two menu items one above the other are no title.
    static func wrapped(query: String, in lines: [OCRLine]) -> [VNCSaysMatch] {
        let wanted = tokens(query)
        guard wanted.count >= 4 else { return [] }
        let read = lines.map { tokens($0.text) }
        var found: [VNCSaysMatch] = []
        for (index, line) in lines.enumerated() {
            let longest = min(read[index].count, wanted.count - 1)
            guard longest >= 2 else { continue }
            for count in stride(from: longest, through: 2, by: -1)
            where Array(read[index].suffix(count)) == Array(wanted.prefix(count)) {
                guard let rest = follow(Array(wanted.dropFirst(count)), below: index, lines, read) else { continue }
                let start = read[index].count - count
                let boxes = Array(tokenWordBoxes(line: line)[start...])
                let box = boxes.contains { $0.isEmpty }
                    ? estimatedBox(tokens: start..<read[index].count, line: line)
                    : unionBox(boxes.flatMap { $0 }, line: line)
                found.append(
                    VNCSaysMatch(
                        text: ([line.text] + rest.lines.map { lines[$0].text }).joined(separator: " "),
                        exact: start == 0 && rest.whole, x: box.x, y: box.y, w: box.w, h: box.h,
                        lineX: line.x, lineY: line.y, lineW: line.w, lineH: line.h))
                break
            }
        }
        return found
    }

    /// The lines below that go on with exactly these words, and whether the last of them ends there too.
    private static func follow(
        _ rest: [String], below index: Int, _ lines: [OCRLine], _ read: [[String]]
    ) -> (lines: [Int], whole: Bool)? {
        let above = lines[index]
        for (next, line) in lines.enumerated() where next != index && !read[next].isEmpty {
            let gap = line.y - (above.y + above.h)
            guard line.y + line.h / 2 > above.y + above.h, gap < max(1, above.h),
                line.x < above.x + above.w, above.x < line.x + line.w,
                line.h * 2 > above.h, above.h * 2 > line.h
            else { continue }
            let words = read[next]
            if words.count >= rest.count {
                if Array(words.prefix(rest.count)) == rest { return ([next], words.count == rest.count) }
            } else if Array(rest.prefix(words.count)) == words,
                let more = follow(Array(rest.dropFirst(words.count)), below: next, lines, read)
            {
                return ([next] + more.lines, more.whole)
            }
        }
        return nil
    }

    private static func tokens(_ text: String) -> [String] {
        normalize(text).split(separator: " ").map { normalize(String($0)) }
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
