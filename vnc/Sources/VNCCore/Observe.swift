import Foundation

/// What an observed ref is: a line of OCR text or a detector box with no readable text.
public enum RefKind: String, Codable, Sendable {
    case text
    case icon
}

/// One ref read off the framebuffer, in framebuffer pixels with the origin at the top-left, the
/// way screens count. `ref` is its 1-based number in reading order.
public struct ObservedBox: Codable, Equatable, Sendable {
    public var ref: Int
    public var kind: RefKind
    public var text: String
    public var confidence: Double
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(
        ref: Int = 0, kind: RefKind = .text, text: String, confidence: Double,
        x: Int, y: Int, w: Int, h: Int
    ) {
        self.ref = ref
        self.kind = kind
        self.text = text
        self.confidence = confidence
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    private enum CodingKeys: String, CodingKey {
        case ref, kind, text, confidence, x, y, w, h
    }

    /// State files written before refs had a kind decode as text.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ref = try container.decode(Int.self, forKey: .ref)
        kind = try container.decodeIfPresent(RefKind.self, forKey: .kind) ?? .text
        text = try container.decode(String.self, forKey: .text)
        confidence = try container.decode(Double.self, forKey: .confidence)
        x = try container.decode(Int.self, forKey: .x)
        y = try container.decode(Int.self, forKey: .y)
        w = try container.decode(Int.self, forKey: .w)
        h = try container.decode(Int.self, forKey: .h)
    }

    /// The point a ref click lands on: the centre of its box, in whole pixels.
    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
}

/// The refs from the latest observe for one endpoint, with the framebuffer size and frame hash they
/// were read from. A later action refuses when the size no longer matches, rather than clicking a
/// coordinate that meant something else.
public struct ObserveState: Codable, Equatable, Sendable {
    public var endpoint: String
    public var width: Int
    public var height: Int
    public var state: String
    public var timestamp: String
    public var refs: [ObservedBox]
    /// The last input point the session knows, used as the input point for a brief reply to
    /// type/key (which carry no coordinates of their own).
    public var pointerX: Int?
    public var pointerY: Int?

    public init(
        endpoint: String, width: Int, height: Int, state: String, timestamp: String, refs: [ObservedBox],
        pointerX: Int? = nil, pointerY: Int? = nil
    ) {
        self.endpoint = endpoint
        self.width = width
        self.height = height
        self.state = state
        self.timestamp = timestamp
        self.refs = refs
        self.pointerX = pointerX
        self.pointerY = pointerY
    }

    private enum CodingKeys: String, CodingKey {
        case endpoint, width, height, state, timestamp, refs, pointerX, pointerY
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = try container.decode(String.self, forKey: .endpoint)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        state = try container.decode(String.self, forKey: .state)
        timestamp = try container.decode(String.self, forKey: .timestamp)
        refs = try container.decode([ObservedBox].self, forKey: .refs)
        pointerX = try container.decodeIfPresent(Int.self, forKey: .pointerX)
        pointerY = try container.decodeIfPresent(Int.self, forKey: .pointerY)
    }

    public var pointer: (x: Int, y: Int)? {
        guard let pointerX, let pointerY else { return nil }
        return (pointerX, pointerY)
    }
}

/// A refusal that means "observe again": the CLI exits 3.
public enum VNCStateError: Error, Equatable, CustomStringConvertible {
    case noState(String)
    case outOfRange(Int, Int)
    case sizeChanged(observedWidth: Int, observedHeight: Int, currentWidth: Int, currentHeight: Int)

    public var description: String {
        switch self {
        case .noState(let endpoint):
            return "no observe state for \(endpoint): run `wrangle vnc observe` first"
        case .outOfRange(let ref, let count):
            return "ref \(ref) is out of range (1...\(count)): observe again"
        case .sizeChanged(let ow, let oh, let cw, let ch):
            return "framebuffer is now \(cw)x\(ch) but the refs were observed at \(ow)x\(oh): observe again"
        }
    }
}

public enum ObservedText {
    /// Numbers boxes in reading order: rows top to bottom (centres within half a line share a row),
    /// then left to right within a row. Ties break on top, centre and text so the numbering is
    /// stable from run to run.
    public static func numbered(_ boxes: [ObservedBox]) -> [ObservedBox] {
        let sorted = boxes.sorted { a, b in
            let tolerance = max(4, min(a.h, b.h) / 2)
            let middleA = a.y + a.h / 2
            let middleB = b.y + b.h / 2
            if abs(middleA - middleB) > tolerance {
                if a.y != b.y { return a.y < b.y }
                return middleA < middleB
            }
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            return a.text < b.text
        }
        return sorted.enumerated().map { index, box in
            var numbered = box
            numbered.ref = index + 1
            return numbered
        }
    }
}

public enum FrameHash {
    /// A short, deterministic hash of the framebuffer pixels (FNV-1a, 64-bit), so two observes of
    /// the same screen say the same state.
    public static func shortHash(_ framebuffer: Framebuffer) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for pixel in framebuffer.pixels {
            hash ^= UInt64(pixel)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(format: "%08x", UInt32(truncatingIfNeeded: hash >> 32))
    }
}

public enum RefResolver {
    /// How far outside a ref box a point may fall and still count as on it: 1% of the screen width.
    public static let defaultToleranceFraction = 0.01

    /// The first ref whose box contains the point, padded by `tolerance` pixels on every side.
    /// Pure, so the escalation check can be unit-tested without a framebuffer or model.
    public static func hit(
        x: Int, y: Int, in boxes: [ObservedBox], tolerance: Double = 0
    ) -> ObservedBox? {
        let pad = tolerance.isFinite && tolerance > 0 ? tolerance : 0
        return boxes.first { box in
            Double(x) >= Double(box.x) - pad && Double(x) <= Double(box.x + box.w) + pad
                && Double(y) >= Double(box.y) - pad && Double(y) <= Double(box.y + box.h) + pad
        }
    }

    /// What the first grounder point landed on, for the auto-escalation rule.
    public enum EscalationCheck: Equatable, Sendable {
        case noRef
        case icon(ref: Int)
        case textMatches(ref: Int, text: String)
        case textMismatch(ref: Int, text: String)
    }

    /// Words that do not identify a target on their own: a ref like "the menu bar icon" should
    /// match on "bar" or "menu" only when the description actually names it, not on filler.
    public static let matchStopwords: Set<String> = [
        "the", "and", "button", "icon", "menu", "for", "with", "from", "into", "that", "this", "its"
    ]

    /// Lowercased with punctuation turned into spaces and runs of whitespace collapsed.
    public static func normalizeText(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) { return Character(scalar) }
            return " "
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    /// Quoted strings in a description, with straight or curly single/double quotes.
    public static func quotedStrings(in text: String) -> [String] {
        var out: [String] = []
        let pattern = #"[\"\u201C\u2018']([^\"\u201D\u2019']+)[\"\u201D\u2019']"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches where match.numberOfRanges > 1 {
            let range = match.range(at: 1)
            if range.location != NSNotFound { out.append(ns.substring(with: range)) }
        }
        return out
    }

    /// Whether a text ref matches the description: case-insensitive with punctuation normalized;
    /// true when the trimmed ref text (>= 2 chars) is contained in the description, or any word of
    /// 3+ letters (minus stopwords) appears as a word in the description, or a quoted string in
    /// the description matches the ref text.
    public static func textMatches(_ refText: String, description: String) -> Bool {
        let trimmedRef = refText.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRef = normalizeText(trimmedRef)
        let normalizedDescription = normalizeText(description)
        guard !normalizedRef.isEmpty, !normalizedDescription.isEmpty else { return false }
        if trimmedRef.count >= 2, normalizedDescription.contains(normalizedRef) { return true }
        let descriptionWords = Set(normalizedDescription.split(separator: " ").map(String.init))
        for word in normalizedRef.split(separator: " ").map(String.init)
        where word.count >= 3 && !matchStopwords.contains(word) {
            if descriptionWords.contains(word) { return true }
        }
        for quoted in quotedStrings(in: description) {
            if normalizeText(quoted) == normalizedRef { return true }
        }
        return false
    }

    /// The auto-escalation check for the first point's hit ref. Only a text ref whose text
    /// matches the description is accepted without escalation.
    public static func checkEscalation(hit: ObservedBox?, description: String) -> EscalationCheck {
        guard let hit else { return .noRef }
        if hit.kind == .icon { return .icon(ref: hit.ref) }
        if textMatches(hit.text, description: description) {
            return .textMatches(ref: hit.ref, text: hit.text)
        }
        return .textMismatch(ref: hit.ref, text: hit.text)
    }

    /// Finds the ref's box, refusing when there is no state or the number is out of range.
    public static func box(for ref: Int, in state: ObserveState?, endpoint: String) throws -> ObservedBox {
        guard let state else { throw VNCStateError.noState(endpoint) }
        guard let box = state.refs.first(where: { $0.ref == ref }) else {
            throw VNCStateError.outOfRange(ref, state.refs.count)
        }
        return box
    }

    /// Turns a box into the point to act on, refusing when the framebuffer changed size since it was
    /// observed. The point is clamped inside the current framebuffer.
    public static func point(
        for box: ObservedBox, state: ObserveState, currentWidth: Int, currentHeight: Int
    ) throws -> (x: Int, y: Int) {
        guard state.width == currentWidth, state.height == currentHeight else {
            throw VNCStateError.sizeChanged(
                observedWidth: state.width, observedHeight: state.height,
                currentWidth: currentWidth, currentHeight: currentHeight)
        }
        guard currentWidth > 0, currentHeight > 0 else { throw VNCStateError.noState(state.endpoint) }
        let x = min(max(0, box.centerX), currentWidth - 1)
        let y = min(max(0, box.centerY), currentHeight - 1)
        return (x, y)
    }

    /// The whole lookup: find the box, check the size, and return its centre.
    public static func resolve(
        ref: Int, state: ObserveState?, currentWidth: Int, currentHeight: Int, endpoint: String
    ) throws -> (x: Int, y: Int) {
        let found = try box(for: ref, in: state, endpoint: endpoint)
        return try point(for: found, state: state!, currentWidth: currentWidth, currentHeight: currentHeight)
    }
}

/// Reads and writes the latest observe for an endpoint under `<home>/vnc/`, atomically and mode
/// 600. `home` is `$WRANGLE_HOME` or `~/.wrangle`.
public enum ObserveStateStore {
    public static func directory(home: String) -> URL {
        URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("vnc", isDirectory: true)
    }

    /// The endpoint reduced to a safe file name: letters, digits, dot, dash and underscore stay,
    /// everything else (the colon between host and port) becomes an underscore.
    public static func fileKey(for endpoint: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let scalars = endpoint.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "_"
        }
        let key = scalars.joined()
        return key.isEmpty ? "endpoint" : key
    }

    public static func fileURL(for endpoint: String, home: String) -> URL {
        directory(home: home).appendingPathComponent("\(fileKey(for: endpoint)).json")
    }

    public static func save(_ state: ObserveState, home: String) throws {
        let manager = FileManager.default
        let dir = directory(home: home)
        try manager.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = fileURL(for: state.endpoint, home: home)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)

        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard manager.createFile(
            atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw VNCStateError.noState("cannot write observe state for \(state.endpoint)") }
        defer { try? manager.removeItem(at: temp) }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temp)
        } else {
            try manager.moveItem(at: temp, to: url)
        }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func load(endpoint: String, home: String) throws -> ObserveState? {
        let url = fileURL(for: endpoint, home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VNCStateError.noState(endpoint)
        }
        do {
            return try JSONDecoder().decode(ObserveState.self, from: data)
        } catch {
            throw VNCStateError.noState(endpoint)
        }
    }
}
