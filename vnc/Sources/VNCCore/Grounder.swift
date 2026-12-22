import Foundation

/// A point on the grounder's 0–1000 grid, origin top-left.
public struct GroundPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Pure pieces of `wrangle vnc ground`: the Holo localization prompt, parsing the model's point
/// reply, mapping it to framebuffer pixels, the close-up crop and the OpenAI-compatible request
/// body. Kept here so they can be tested without a VNC connection or a running server.
public enum Grounder {
    public static let defaultModel = "mlx-community/Holo-3.1-4B-4bit"
    public static let defaultEscalateModel = "mlx-community/Holo4-35B-A3B-4bit"
    /// The width the framebuffer is resized to before it is sent to the grounder. One constant so
    /// a sweep can change the default in one place; WRANGLE_VNC_GROUNDER_WIDTH overrides it per call.
    public static let defaultWidth = 1280
    /// The escalation model's default width. A sweep on 59 targets (Dec 2026) found Holo4-35B-A3B
    /// at 94.9% with 1600 px against 86.4% at 1280 px (Holo3.1-4B tied at 1280 and 1600), so the
    /// escalation gets more pixels; WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH overrides it.
    public static let defaultEscalateWidth = 1600
    public static let minWidth = 320
    public static let maxWidth = 4096
    public static let schema =
        #"{"properties":{"x":{"description":"X coordinate as integer in [0, 1000]","maximum":1000,"minimum":0,"type":"integer"},"y":{"description":"Y coordinate as integer in [0, 1000]","maximum":1000,"minimum":0,"type":"integer"}},"required":["x","y"],"type":"object"}"#

    /// The official H Company localization prompt used in the on-device grounding benchmark
    /// (Holo3.1-4B), with the description substituted into the target slot.
    public static func prompt(for description: String) -> String {
        "Localize an element on the GUI image according to the provided target and output a click position. \n"
            + " * You must output a valid JSON following the format: \(schema) \n"
            + " Your target is: \n \(description)"
    }

    /// The OpenAI-compatible `/chat/completions` body for one ground request.
    public static func requestBody(model: String, prompt: String, imageDataURL: String) -> Data {
        let payload: [String: Any] = [
            "model": model,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        // The picture first: with the words first the small model finds 43 of 59 targets, not 48.
                        ["type": "image_url", "image_url": ["url": imageDataURL]],
                        ["type": "text", "text": prompt],
                    ],
                ]
            ],
            "temperature": 0,
            "max_tokens": 32,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
    }

    private static let number = #"[-+]?\d+(?:\.\d+)?"#

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: text, options: [], range: full) else { return nil }
        var out: [String] = []
        for index in 1..<match.numberOfRanges {
            let range = match.range(at: index)
            out.append(range.location == NSNotFound ? "" : ns.substring(with: range))
        }
        return out
    }

    private static func checked(_ xText: String, _ yText: String) -> GroundPoint? {
        guard let x = Double(xText), let y = Double(yText), x.isFinite, y.isFinite,
            (0...1000).contains(x), (0...1000).contains(y)
        else { return nil }
        return GroundPoint(x: x, y: y)
    }

    /// Parse a point on the 0–1000 grid from the model's text. Accepts Holo's JSON
    /// `{"x":512,"y":230}`, `x=512 y=230`, `{"point_2d":[512,230]}`, `click(512, 230)`,
    /// `(512, 230)`, `[512,230]` and a bare pair of numbers. A matched point outside 0–1000 is
    /// rejected (nil) rather than falling through to another pair in the text.
    public static func parsePoint(_ text: String) -> GroundPoint? {
        guard !text.isEmpty else { return nil }
        let n = number

        // x=512 y=230 (either order)
        if let x = groups(#"\bx\s*=\s*(\#(n))"#, in: text),
            let y = groups(#"\by\s*=\s*(\#(n))"#, in: text)
        {
            return checked(x[0], y[0])
        }
        // Holo's JSON: {"x": 512, "y": 230}
        if let x = groups(#""x"\s*:\s*(\#(n))"#, in: text),
            let y = groups(#""y"\s*:\s*(\#(n))"#, in: text)
        {
            return checked(x[0], y[0])
        }
        // Qwen-style JSON: {"point_2d": [512, 230]} / "point": [x, y]
        if let pair = groups(#""?point(?:_2d)?"?\s*:\s*\[\s*(\#(n))\s*,\s*(\#(n))"#, in: text) {
            return checked(pair[0], pair[1])
        }
        // click(x, y)
        if let pair = groups(#"click\s*\(\s*(\#(n))\s*,\s*(\#(n))"#, in: text) {
            return checked(pair[0], pair[1])
        }
        // (x, y) or [x, y]
        if let pair = groups(#"[\[\(]\s*(\#(n))\s*,\s*(\#(n))"#, in: text) {
            return checked(pair[0], pair[1])
        }
        // Bare pair: "512, 230" or "512 230"
        if let pair = groups(#"(\#(n))(?:\s*,\s*|\s+)(\#(n))"#, in: text) {
            return checked(pair[0], pair[1])
        }
        return nil
    }

    /// Map a 0–1000 point onto a `width`×`height` framebuffer, rounding to the nearest pixel and
    /// clamping to the last pixel so 1000 stays inside the screen.
    public static func pixelPoint(_ point: GroundPoint, width: Int, height: Int) -> (x: Int, y: Int)? {
        guard width > 0, height > 0, point.x.isFinite, point.y.isFinite,
            (0...1000).contains(point.x), (0...1000).contains(point.y)
        else { return nil }
        let rawX = Int((point.x / 1000.0 * Double(width)).rounded())
        let rawY = Int((point.y / 1000.0 * Double(height)).rounded())
        return (min(max(rawX, 0), width - 1), min(max(rawY, 0), height - 1))
    }

    /// A square close-up around the point, about `fraction` of the framebuffer width, shifted to
    /// stay inside the screen.
    public static func cropRect(
        pointX: Int, pointY: Int, width: Int, height: Int, fraction: Double = 0.25
    ) -> Framebuffer.Rect? {
        guard width > 0, height > 0, fraction > 0, fraction.isFinite else { return nil }
        let side = min(width, height, max(1, Int((Double(width) * fraction).rounded())))
        let x0 = min(max(pointX - side / 2, 0), width - side)
        let y0 = min(max(pointY - side / 2, 0), height - side)
        return Framebuffer.Rect(x: x0, y: y0, width: side, height: side)
    }

    /// The second look: a quarter of the screen each way around the first point, sent `closeUpWidth` wide. It
    /// keeps enough around the target to recognise it by; a tight 400 px square lost more points than it won.
    public static let closeUpWidth = 960

    public static func closeUpRect(pointX: Int, pointY: Int, width: Int, height: Int) -> Framebuffer.Rect? {
        guard width >= 4, height >= 4 else { return nil }
        let w = width / 4, h = height / 4
        return Framebuffer.Rect(
            x: min(max(pointX - w / 2, 0), width - w), y: min(max(pointY - h / 2, 0), height - h), width: w, height: h)
    }

    /// Whether a width override is an allowed integer (320...4096).
    public static func isValidWidth(_ width: Int) -> Bool {
        width >= minWidth && width <= maxWidth
    }

    /// The width actually sent: the configured width (default `defaultWidth`), never wider than the
    /// native framebuffer so a small screen is never upscaled.
    public static func effectiveWidth(
        configured: Int?, nativeWidth: Int, fallback: Int = defaultWidth
    ) -> Int {
        let wanted = configured ?? fallback
        return max(1, min(wanted, nativeWidth))
    }

    /// A short name for a model id, for the point line: `mlx-community/Holo-3.1-4B-4bit` becomes
    /// `holo-3.1-4b` and `mlx-community/Holo4-35B-A3B-4bit` becomes `holo4-35b`.
    public static func shortModelName(_ model: String) -> String {
        var name = model.split(separator: "/").last.map(String.init) ?? model
        name = name.lowercased()
        for suffix in ["-4bit", "-a3b"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name
    }

    /// Print whole model coordinates without a trailing `.0`, keeping a decimal when present.
    public static func formatCoordinate(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }
}
