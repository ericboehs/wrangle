import CoreGraphics

/// Which of several alike belongs to something: the Edit button of one card in a list of cards. Counting them by eye goes
/// wrong, so the words of the card itself decide.
extension NamedTree {
    /// The control `query` names that goes with the words `near`: the one in the same part of the window, or, as browsers
    /// leave out the boxes a page draws around its cards, the one in the same row or right below. Nil when in doubt.
    public func partner(of query: String, near: String) -> Int? {
        guard complete else { return nil }
        let controls = named(query)
        guard !controls.isEmpty else { return nil }
        let anchors = anchors(near)
        let found = inSamePart(controls, anchors) ?? besides(controls, anchors)
        return found
    }

    private func named(_ query: String) -> Set<Int> {
        let wanted = Said(query)
        var exact = Set<Int>(), inside = Set<Int>()
        for (index, node) in nodes.enumerated() where node.shown != nil && node.enabled {
            guard let match = Self.match(wanted, anyOf: node.names.map(Said.init)), let control = control(of: index),
                  nodes[control].shown != nil else { continue }
            if match == .exact { exact.insert(control) } else { inside.insert(control) }
        }
        return exact.isEmpty ? inside : exact
    }

    /// Where the words are: the shortest texts with them, as a sentence about everything may mention one thing too.
    private func anchors(_ near: String) -> [Int] {
        let wanted = Said(near)
        let found = nodes.indices.compactMap { index -> (index: Int, length: Int)? in
            guard nodes[index].shown != nil else { return nil }
            let lengths = nodes[index].names.map(Said.init).filter { Self.match(wanted, $0) != nil }.map(\.words.count)
            return lengths.min().map { (index, $0) }
        }
        let shortest = found.map(\.length).min()
        return found.filter { $0.length == shortest }.map(\.index)
    }

    private func inSamePart(_ controls: Set<Int>, _ anchors: [Int]) -> Int? {
        // How many of them each part of the window holds, and one of those.
        var held = [Int: (count: Int, one: Int)]()
        for control in controls {
            for part in [control] + ancestors(of: control) { held[part] = ((held[part]?.count ?? 0) + 1, control) }
        }
        var found = Set<Int>()
        for index in anchors {
            guard let part = ([index] + ancestors(of: index)).first(where: { held[$0] != nil }), let here = held[part],
                  here.count == 1, !["AXWebArea", "AXWindow", "AXScrollArea"].contains(nodes[part].role) else { continue }
            found.insert(here.one)
        }
        return found.count == 1 ? found.first : nil
    }

    private func besides(_ controls: Set<Int>, _ anchors: [Int]) -> Int? {
        let texts = nodes.indices.filter { nodes[$0].role == "AXStaticText" && nodes[$0].shown != nil }
        var found = Set<Int>()
        for index in Set(anchors.flatMap { anchor in texts.filter { $0 == anchor || ancestors(of: $0).contains(anchor) }.prefix(1) }) {
            guard let one = beside(index, controls, texts) else { return nil }
            found.insert(one)
        }
        return found.count == 1 ? found.first : nil
    }

    private func beside(_ anchor: Int, _ controls: Set<Int>, _ texts: [Int]) -> Int? {
        let words = nodes[anchor].frame
        func alike(_ other: Int) -> Bool {
            guard other != anchor else { return true }
            let frame = nodes[other].frame
            let times = max(frame.height, words.height) / max(1, min(frame.height, words.height))
            // A title that wraps is two or three lines high.
            return times.rounded() <= 3 && abs(times - times.rounded()) < 0.08
        }
        func inRow(_ one: CGRect, _ other: CGRect) -> Bool { min(one.maxY, other.maxY) - max(one.minY, other.minY) > min(one.height, other.height) / 2 }
        let row = controls.filter { inRow(nodes[$0].frame, words) }
        if !row.isEmpty {
            // Two titles in one row are two cards side by side, unless each stands right before its own control.
            let right = row.filter { nodes[$0].frame.minX >= words.maxX }.min { nodes[$0].frame.minX < nodes[$1].frame.minX }
            guard let right else { return nil }
            let gap = words.maxX...nodes[right].frame.minX
            let rival = controls.count > 1 && row.count > 1 && texts.contains {
                $0 != anchor && alike($0) && inRow(nodes[$0].frame, words) && gap.contains(nodes[$0].frame.midX)
            }
            return rival ? nil : right
        }
        func inColumn(_ one: CGRect, _ other: CGRect) -> Bool { one.minX < other.maxX && other.minX < one.maxX }
        let below = controls.filter { nodes[$0].frame.minY >= words.maxY && inColumn(nodes[$0].frame, words) }
            .min { nodes[$0].frame.minY < nodes[$1].frame.minY }
        guard let below else { return nil }
        // Another title in between is the next card, and the control is that one's.
        let rival = texts.contains {
            let frame = nodes[$0].frame
            return $0 != anchor && alike($0) && abs(frame.minX - words.minX) < 4 && frame.minY >= words.maxY - 1
                && frame.maxY <= nodes[below].frame.minY + 1
        }
        return rival ? nil : below
    }
}

extension VNCSays {
    /// The numbered places, each with the texts closest to it, so that nobody has to count them in a picture.
    public static func surroundings(of places: [VNCSaysMatch], in lines: [OCRLine], limit: Int = 12) -> [String] {
        places.prefix(limit).enumerated().map { index, place in
            let close = lines.filter { line in
                !places.contains { $0.lineX == line.x && $0.lineY == line.y } && line.text.count > 2
            }.map { line -> (text: String, far: Double) in
                let down = Double(max(0, max(line.y - (place.y + place.h), place.y - (line.y + line.h))))
                let across = Double(max(0, max(line.x - (place.x + place.w), place.x - (line.x + line.w))))
                // What stands above or before a control names it more often than what follows.
                return (line.text, down + across * 1.5 + (line.y > place.y + place.h ? Double(place.h) * 4 : 0))
            }.sorted { $0.far < $1.far }.prefix(4).map { VNCBatchReport.quotedText($0.text) }
            return "  \(index + 1). \(VNCBatchReport.quotedText(place.text)) close to \(close.joined(separator: ", "))"
        }
    }
}
