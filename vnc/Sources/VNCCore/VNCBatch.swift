import CoreFoundation
import Foundation

/// One target of a batch step: a ref from the last observe, or framebuffer pixels.
public enum VNCBatchTarget: Equatable, Sendable {
    case ref(Int)
    case point(Int, Int)
    case says(String)
}

/// One validated step of `wrangle vnc steps --batch`. Parsing does everything that does not need
/// the server or the observe state; `VNCBatchValidator` does the rest before any input is sent.
public enum VNCBatchAction: Equatable, Sendable {
    case click(target: VNCBatchTarget, button: UInt8, count: Int)
    case type(text: String, runs: [VNCInput.TypeRun])
    case key(combo: String, keysyms: [UInt32])
    case scroll(target: VNCBatchTarget, dy: Int, dx: Int)
    case drag(from: VNCBatchTarget, to: VNCBatchTarget)
}

public struct VNCBatchStep: Equatable, Sendable {
    public var action: VNCBatchAction
    /// Seconds to wait after this step instead of the default pacing; nil means default.
    public var wait: Double?
    /// Text the screen must show once this step has worked, or the batch stops there.
    public var expect: String?
    /// Which of several places that say a click's words, as `VNCSays.places` counts them; -1 is the last.
    public var number: Int?
    /// Words of the card or row whose control a click means, when several say the same.
    public var near: String?
    /// Wrap typed text in the terminal's bracketed paste sequence (Neovim inserts it literally).
    public var bracket: Bool

    public init(action: VNCBatchAction, wait: Double? = nil, expect: String? = nil, number: Int? = nil, near: String? = nil,
                bracket: Bool = false) {
        self.action = action
        self.wait = wait
        self.expect = expect
        self.number = number
        self.near = near
        self.bracket = bracket
    }

    /// Every ref this step would act on, in the order it would use them.
    public var refs: [Int] {
        switch action {
        case .click(let target, _, _), .scroll(let target, _, _):
            return target.refs
        case .drag(let from, let to):
            return from.refs + to.refs
        case .type, .key:
            return []
        }
    }

    public var usesRef: Bool { !refs.isEmpty }
}

extension VNCBatchTarget {
    var refs: [Int] {
        if case .ref(let number) = self { return [number] }
        return []
    }

    var point: (x: Int, y: Int)? {
        if case .point(let x, let y) = self { return (x, y) }
        return nil
    }

    var says: String? {
        if case .says(let text) = self { return text }
        return nil
    }
}

public enum VNCBatch {
    public static let maxSteps = 16
    public static let maxWait: Double = 5

    /// Parses and validates the whole JSON batch without touching the connection. Any unknown
    /// field or action, missing field, bad value or bad key combo is a usage error.
    public static func parse(_ json: String, asciiOnly: Bool, typedTab: Bool = false) throws -> [VNCBatchStep] {
        guard let data = json.data(using: .utf8),
            let raw = try? JSONSerialization.jsonObject(with: data)
        else { throw VNCUsageError("--batch must be JSON") }
        guard let list = raw as? [Any] else {
            throw VNCUsageError("--batch must be a JSON list of steps")
        }
        guard (1...maxSteps).contains(list.count) else {
            throw VNCUsageError("--batch takes 1 to \(maxSteps) steps")
        }
        return try list.enumerated().map { index, item in
            try parseStep(item, number: index + 1, asciiOnly: asciiOnly, typedTab: typedTab)
        }
    }

    private static func parseStep(_ item: Any, number: Int, asciiOnly: Bool, typedTab: Bool) throws -> VNCBatchStep {
        guard let fields = item as? [String: Any] else {
            throw VNCUsageError("step \(number): must be an object")
        }
        guard let actionName = fields["action"] as? String else {
            throw VNCUsageError("step \(number): missing field \"action\"")
        }
        var allowed: Set<String>
        switch actionName {
        case "click":
            allowed = ["action", "ref", "x", "y", "says", "button", "count", "number", "near", "wait"]
        case "type":
            allowed = ["action", "text", "wait", "bracket"]
        case "key":
            allowed = ["action", "key", "wait"]
        case "scroll":
            allowed = ["action", "ref", "x", "y", "says", "dy", "dx", "wait"]
        case "drag":
            allowed = [
                "action", "from_ref", "to_ref", "from_x", "from_y", "to_x", "to_y", "wait",
            ]
        default:
            throw VNCUsageError("step \(number): unknown action \(actionName.inspectable)")
        }
        allowed.insert("expect")
        for key in fields.keys where !allowed.contains(key) {
            throw VNCUsageError("step \(number): unknown field \(key.inspectable)")
        }
        let wait = try optionalDouble(fields["wait"], "wait", step: number, range: 0...maxWait)
        let expect = try optionalString(fields["expect"], "expect", step: number)
        guard expect.map({ !VNCSays.normalize($0).isEmpty }) ?? true else {
            throw VNCUsageError("step \(number): expect must not be empty")
        }

        let action: VNCBatchAction
        switch actionName {
        case "click":
            let target = try parseTarget(
                fields, ref: "ref", x: "x", y: "y", says: "says", step: number, required: true)
            let buttonName = try optionalString(fields["button"], "button", step: number) ?? "left"
            let button = try VNCInput.button(named: buttonName)
            let count = try optionalInt(fields["count"], "count", step: number) ?? 1
            guard count >= 1 else {
                throw VNCUsageError("step \(number): count must be at least 1")
            }
            action = .click(target: target, button: button, count: count)
        case "type":
            guard let text = fields["text"] as? String else {
                throw VNCUsageError("step \(number): missing field \"text\"")
            }
            let runs = try VNCInput.splitTypeText(text, asciiOnly: asciiOnly, typedTab: typedTab)
            action = .type(text: text, runs: runs)
        case "key":
            guard let combo = fields["key"] as? String else {
                throw VNCUsageError("step \(number): missing field \"key\"")
            }
            do {
                action = .key(combo: combo, keysyms: try VNCInput.parseKeyCombo(combo))
            } catch let error as VNCUsageError {
                throw VNCUsageError("step \(number): \(error.message)")
            }
        case "scroll":
            let target = try parseTarget(
                fields, ref: "ref", x: "x", y: "y", says: "says", step: number, required: true)
            let dyText = fields["dy"]
            let dxText = fields["dx"]
            let dy = try optionalInt(dyText, "dy", step: number) ?? (dxText == nil ? 1 : 0)
            let dx = try optionalInt(dxText, "dx", step: number) ?? 0
            action = .scroll(target: target, dy: dy, dx: dx)
        default:  // drag
            let hasRefs = fields["from_ref"] != nil || fields["to_ref"] != nil
            let hasCoords = ["from_x", "from_y", "to_x", "to_y"].contains { fields[$0] != nil }
            if hasRefs && hasCoords {
                throw VNCUsageError(
                    "step \(number): drag takes either from_ref/to_ref or from_x/from_y/to_x/to_y, not both")
            }
            if hasRefs {
                let from = try parseTarget(
                    fields, ref: "from_ref", x: nil, y: nil, step: number, required: true)
                let to = try parseTarget(fields, ref: "to_ref", x: nil, y: nil, step: number, required: true)
                action = .drag(from: from, to: to)
            } else if hasCoords {
                let from = try parseTarget(
                    fields, ref: nil, x: "from_x", y: "from_y", step: number, required: true)
                let to = try parseTarget(
                    fields, ref: nil, x: "to_x", y: "to_y", step: number, required: true)
                action = .drag(from: from, to: to)
            } else {
                throw VNCUsageError(
                    "step \(number): drag needs from_ref and to_ref, or from_x/from_y/to_x/to_y")
            }
        }
        let which = try optionalInt(fields["number"], "number", step: number)
        if let which {
            guard which == -1 || (1...999).contains(which), case .click(.says, _, _) = action else {
                throw VNCUsageError("step \(number): number goes with says, from 1, or -1 for the last")
            }
        }
        let near = try optionalString(fields["near"], "near", step: number)
        if let near {
            guard which == nil, !near.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .click(.says, _, _) = action else {
                throw VNCUsageError("step \(number): near goes with says, without a number")
            }
        }
        var bracket = false
        if let raw = fields["bracket"] {
            guard case .type = action, let value = raw as? Bool else {
                throw VNCUsageError("step \(number): bracket goes with type and must be true or false")
            }
            bracket = value
        }
        return VNCBatchStep(action: action, wait: wait, expect: expect, number: which, near: near, bracket: bracket)
    }

    /// Parses a ref, an x/y pair or a says text; `required` is true for actions that always need
    /// a target.
    private static func parseTarget(
        _ fields: [String: Any], ref: String?, x: String?, y: String?, says: String? = nil,
        step: Int, required: Bool
    ) throws -> VNCBatchTarget {
        let hasRef = ref != nil && fields[ref!] != nil
        let hasX = x != nil && fields[x!] != nil
        let hasY = y != nil && fields[y!] != nil
        let hasSays = says != nil && fields[says!] != nil
        if hasSays && (hasRef || hasX || hasY) {
            throw VNCUsageError("step \(step): takes either ref, x/y, or says, not both")
        }
        if hasRef && (hasX || hasY) {
            throw VNCUsageError("step \(step): takes either \(ref!) or \(x!)/\(y!), not both")
        }
        if hasSays, let says {
            let text = try optionalString(fields[says], says, step: step) ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw VNCUsageError("step \(step): says must not be empty")
            }
            return .says(text)
        }
        if hasRef {
            let number = try int(fields[ref!], ref!, step: step)
            return .ref(number)
        }
        if hasX || hasY {
            guard hasX && hasY, let x, let y else {
                throw VNCUsageError("step \(step): \(x ?? "x") and \(y ?? "y") are both required")
            }
            return .point(try int(fields[x]!, x, step: step), try int(fields[y]!, y, step: step))
        }
        guard required else { throw VNCUsageError("step \(step): missing target") }
        let names = [ref, x, y, says].compactMap { $0 }.joined(separator: "/")
        throw VNCUsageError("step \(step): missing target field \(names)")
    }

    private static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func int(_ value: Any?, _ name: String, step: Int) throws -> Int {
        guard let value else { throw VNCUsageError("step \(step): missing field \"\(name)\"") }
        guard let number = value as? NSNumber, !isBoolean(value) else {
            throw VNCUsageError("step \(step): \(name) must be an integer")
        }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(),
            double >= Double(Int.min), double <= Double(Int.max)
        else { throw VNCUsageError("step \(step): \(name) must be an integer") }
        return Int(double)
    }

    private static func optionalInt(_ value: Any?, _ name: String, step: Int) throws -> Int? {
        guard value != nil else { return nil }
        return try int(value, name, step: step)
    }

    private static func optionalString(_ value: Any?, _ name: String, step: Int) throws -> String? {
        guard let value else { return nil }
        guard let text = value as? String else {
            throw VNCUsageError("step \(step): \(name) must be a string")
        }
        return text
    }

    private static func optionalDouble(
        _ value: Any?, _ name: String, step: Int, range: ClosedRange<Double>
    ) throws -> Double? {
        guard let value else { return nil }
        guard let number = value as? NSNumber, !isBoolean(value) else {
            throw VNCUsageError("step \(step): \(name) must be a number")
        }
        let double = number.doubleValue
        guard double.isFinite, range.contains(double) else {
            throw VNCUsageError(
                "step \(step): \(name) must be between \(range.lowerBound) and \(range.upperBound) seconds")
        }
        return double
    }
}

/// Checks the parts of a batch that need the framebuffer size and the saved observe state, so a
/// bad ref or off-screen point stops the command before any step is sent.
public enum VNCBatchValidator {
    public static func validate(
        _ steps: [VNCBatchStep], state: ObserveState?, width: Int, height: Int, endpoint: String
    ) throws {
        if steps.contains(where: \.usesRef) {
            guard let state else { throw VNCStateError.noState(endpoint) }
            guard state.width == width, state.height == height else {
                throw VNCStateError.sizeChanged(
                    observedWidth: state.width, observedHeight: state.height,
                    currentWidth: width, currentHeight: height)
            }
            for ref in steps.flatMap(\.refs) {
                _ = try RefResolver.box(for: ref, in: state, endpoint: endpoint)
            }
        }
        for step in steps {
            for target in step.targets {
                guard case .point(let x, let y) = target else { continue }
                guard VNCInput.pointInBounds(x: x, y: y, width: width, height: height) else {
                    throw VNCUsageError("point \(x),\(y) is outside the \(width)x\(height) framebuffer")
                }
            }
        }
    }
}

extension VNCBatchStep {
    var targets: [VNCBatchTarget] {
        switch action {
        case .click(let target, _, _), .scroll(let target, _, _):
            return [target]
        case .drag(let from, let to):
            return [from, to]
        case .type, .key:
            return []
        }
    }
}

/// Compares a ref's box (plus a small margin) between the frame before the batch and the frame
/// before a later step. It compares edge maps rather than raw pixels: a blinking text cursor, a
/// mouse pointer and a hover highlight add or recolor little structure, while a menu, dialog or
/// scrolled page replaces it. The threshold is a fraction of the padded box and a minimum count.
public enum ScreenChange {
    public static let defaultMargin = 6
    public static let edgeThreshold = 40
    public static let materialFraction = 0.10
    public static let minimumMismatch = 12

    public static func materiallyChanged(
        before: Framebuffer, after: Framebuffer, box: ObservedBox, margin: Int = defaultMargin
    ) -> Bool {
        guard before.width == after.width, before.height == after.height else { return true }
        let x0 = max(0, box.x - margin)
        let y0 = max(0, box.y - margin)
        let x1 = min(before.width, box.x + box.w + margin)
        let y1 = min(before.height, box.y + box.h + margin)
        let width = x1 - x0
        let height = y1 - y0
        guard width > 0, height > 0 else { return false }
        var mismatches = 0
        for y in y0..<y1 {
            for x in x0..<x1 where isEdge(before, x: x, y: y) != isEdge(after, x: x, y: y) {
                mismatches += 1
            }
        }
        let area = width * height
        return mismatches >= minimumMismatch
            && Double(mismatches) / Double(area) >= materialFraction
    }

    private static func isEdge(_ frame: Framebuffer, x: Int, y: Int) -> Bool {
        guard let pixel = frame.pixel(x: x, y: y) else { return false }
        let right = frame.pixel(x: x + 1, y: y) ?? pixel
        let below = frame.pixel(x: x, y: y + 1) ?? pixel
        return delta(pixel, right) > edgeThreshold || delta(pixel, below) > edgeThreshold
    }

    private static func delta(_ a: UInt32, _ b: UInt32) -> Int {
        let dr = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
        let dg = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
        let db = abs(Int(a & 0xFF) - Int(b & 0xFF))
        return max(dr, max(dg, db))
    }
}

/// Formats the step lines and the batch summary. Typed text is shortened and never printed in full.
public enum VNCBatchReport {
    public static let textLimit = 40

    public static func stepLine(
        number: Int, step: VNCBatchStep, state: ObserveState?, stopped: Bool,
        reason: String? = nil, point: VNCBatchPoint? = nil
    ) -> String {
        let status = stopped ? (reason ?? "STOPPED: the screen changed there; look again") : "ok"
        let whereText = point.map { " at \($0.x),\($0.y)" } ?? ""
        return "step \(number) \(describe(step, state: state))\(whereText) \(status)"
    }

    public static let nothingChanged = "but nothing on the screen changed"

    public static func matchLine(_ match: VNCSaysMatch) -> String {
        "  \(quoted(shorten(match.text))) at \(match.x),\(match.y) \(match.w)x\(match.h)"
    }

    /// The places a click may mean, numbered as `number` counts them.
    public static func numberedLines(_ matches: [VNCSaysMatch], limit: Int = 12) -> [String] {
        matches.prefix(limit).enumerated().map { "  \($0 + 1)." + matchLine($1).dropFirst() }
            + (matches.count > limit ? ["  and \(matches.count - limit) more"] : [])
    }

    public static func quotedText(_ text: String) -> String { quoted(shorten(text)) }

    public static func batchLine(completed: Int, total: Int) -> String {
        "batch   \(completed) of \(total) done"
    }

    public static func describe(_ step: VNCBatchStep, state: ObserveState?) -> String {
        switch step.action {
        case .click(let target, _, _):
            let which = step.number.map { $0 == -1 ? "the last " : "#\($0) " } ?? ""
            let card = step.near.map { " for \(quotedText($0))" } ?? ""
            return "click \(which)\(label(target, state: state))\(card)"
        case .type(let text, _):
            return "type \(quoted(shorten(text)))"
        case .key(let combo, _):
            return "key \(quoted(shorten(combo)))"
        case .scroll(let target, _, _):
            return "scroll \(label(target, state: state))"
        case .drag(let from, let to):
            return "drag \(label(from, state: state)) -> \(label(to, state: state))"
        }
    }

    public static func shorten(_ text: String, limit: Int = textLimit) -> String {
        let flat = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\"", with: "\\\"")
        if flat.count <= limit { return flat }
        return String(flat.prefix(limit)) + "…"
    }

    private static func quoted(_ text: String) -> String { "\"\(text)\"" }

    private static func label(_ target: VNCBatchTarget, state: ObserveState?) -> String {
        switch target {
        case .point(let x, let y):
            return "\(x),\(y)"
        case .ref(let number):
            guard let box = state?.refs.first(where: { $0.ref == number }) else { return "#\(number)" }
            if box.kind == .icon || box.text.isEmpty { return "#\(number) [icon]" }
            return quoted(shorten(box.text))
        case .says(let text):
            return quoted(shorten(text))
        }
    }
}

public struct VNCBatchPoint: Equatable, Sendable {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

public struct VNCBatchOutcome: Sendable {
    public var completed: Int
    /// Zero-based index of the step that was stopped, or nil when the whole batch ran.
    public var stoppedAt: Int?
    /// The frame that caused a stop, so the caller can still observe and report it.
    public var finalFrame: Framebuffer?
    public var lastPointer: VNCBatchPoint?
    /// It stopped because the words of a step are on the screen nowhere, or in several places, and no control's name
    /// settled it: that step sent nothing. False when what has the name was found and may not be clicked.
    public var unresolved = false
}

/// Runs the validated steps in order: refreshes and compares before every later ref step, sends
/// through the caller's closures, and stops before a step whose target changed. Pure apart from
/// those closures, so ordering and stopping can be unit-tested with a replay transport.
/// `previousStepFrame`: the picture from before a step that was done another way right before these.
public enum VNCBatchRunner {
    public static func run(
        steps: [VNCBatchStep],
        baseline: Framebuffer,
        previousStepFrame: Framebuffer? = nil,
        state: ObserveState?,
        lastPointer: VNCBatchPoint?,
        firstNumber: Int = 1,
        send: (VNCBatchStep, [VNCBatchPoint]) async throws -> Void,
        refresh: () async throws -> Framebuffer,
        pace: (VNCBatchStep) async throws -> Void,
        report: (String) -> Void,
        recognize: ((Framebuffer) async throws -> [OCRLine])? = nil,
        refreshQuick: (() async throws -> Framebuffer)? = nil,
        remark: () -> String? = { nil },
        reviewExact: Bool = false,
        named: ((String, Int?, [VNCSaysMatch]) async throws -> NamedFind)? = nil,
        certainName: String? = nil,
        singleRead: Bool = false,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> VNCBatchOutcome {
        var completed = 0
        var pointer = lastPointer
        var previousStepFrame = previousStepFrame
        for (index, step) in steps.enumerated() {
            let query = saysQuery(in: step)
            let nextQuery = index + 1 < steps.count ? saysQuery(in: steps[index + 1]) : nil
            var current: Framebuffer?
            if index > 0 {
                if step.usesRef || query != nil || nextQuery != nil {
                    current = try await refresh()
                }
            } else {
                current = baseline
            }
            if index > 0, step.usesRef, let current {
                let changed = step.refs.contains { ref in
                    guard let box = state?.refs.first(where: { $0.ref == ref }) else { return false }
                    return ScreenChange.materiallyChanged(before: baseline, after: current, box: box)
                }
                if changed {
                    report(VNCBatchReport.stepLine(number: index + firstNumber, step: step, state: state, stopped: true))
                    return VNCBatchOutcome(
                        completed: completed, stoppedAt: index, finalFrame: current, lastPointer: pointer)
                }
            }
            func missing(_ words: String, find: NamedFind?, frame: Framebuffer?) -> VNCBatchOutcome {
                let reason = "STOPPED: could not read \(VNCBatchReport.quotedText(words)) on the screen"
                    + (find?.note.map { "; \($0)" } ?? "")
                report(VNCBatchReport.stepLine(number: index + firstNumber, step: step, state: state, stopped: true, reason: reason))
                return VNCBatchOutcome(completed: completed, stoppedAt: index, finalFrame: frame,
                                       lastPointer: pointer, unresolved: find?.refused != true)
            }
            var resolvedPoints: [VNCBatchPoint]?
            if let query {
                guard let recognize else { throw VNCUsageError("says needs text recognition") }
                let startFrame = current ?? baseline
                let early = firstNumber == 1 && steps.count == 1 && named != nil && certainName == query
                    && step.number == nil && previousStepFrame == nil
                var resolution = try await resolveSays(
                    query: query, number: step.number, frame: startFrame, previousFrame: previousStepFrame,
                    recognize: recognize, refresh: refresh, refreshQuick: refreshQuick, reviewExact: reviewExact,
                    certainName: early || singleRead)
                var find: NamedFind?
                if early, resolution.decision == .none, let named, case .click = step.action {
                    let quick = try await named(query, nil, [])
                    if quick.decision == .none && !quick.refused {
                        // The sheet may not have appeared yet. Resume normal polling and resolution.
                        resolution = try await resolveSays(query: query, frame: startFrame, previousFrame: nil,
                            recognize: recognize, refresh: refresh, refreshQuick: refreshQuick, reviewExact: reviewExact)
                    } else {
                        find = quick
                    }
                }
                var decision = find?.decision ?? resolution.decision
                // The words are nowhere to be read, or in several places: what the app calls its controls may tell.
                // A number counts the places on the screen; only when there are none does it count the names.
                if find == nil, let named, step.number == nil || decision == .none, case .click = step.action {
                    switch decision {
                    case .found: break
                    case .none:
                        find = try await named(query, step.number, [])
                        if let find { decision = find.decision }
                    case .ambiguous(let places):
                        find = try await named(query, nil, places)
                        if let found = find?.decision, case .found = found { decision = found }
                    }
                }
                // A name that was found but may not be clicked is no reason to try it another way.
                let unresolved = find?.refused != true
                switch decision {
                case .found(let match):
                    current = resolution.frame // what the next step compares with
                    resolvedPoints = [VNCBatchPoint(x: match.centerX, y: match.centerY)]
                case .ambiguous(let matches):
                    let numbered = find?.numbered ?? true
                    let reason = if resolution.decision == .none {
                        "STOPPED: \(matches.count == 1 ? "only 1 thing has" : "\(matches.count) things have") that name; say "
                            + (numbered ? "which by its number, or more of it" : "more of it")
                    } else if step.number != nil {
                        "STOPPED: only \(matches.count) on the screen say\(matches.count == 1 ? "s" : "") that"
                    } else {
                        "STOPPED: \(matches.count) places on the screen say that, none new; say "
                            + (numbered ? "which by its number" : "more of the words")
                    }
                    report(
                        VNCBatchReport.stepLine(
                            number: index + firstNumber, step: step, state: state, stopped: true, reason: reason))
                    // Only what a number would count is numbered.
                    (numbered ? VNCBatchReport.numberedLines(matches) : matches.map(VNCBatchReport.matchLine)).forEach(report)
                    return VNCBatchOutcome(
                        completed: completed, stoppedAt: index, finalFrame: resolution.frame,
                        lastPointer: pointer, unresolved: unresolved)
                case .none:
                    return missing(query, find: find, frame: resolution.frame)
                }
            }
            let targets = try resolvedPoints ?? points(
                for: step, state: state, width: baseline.width, height: baseline.height)
            do {
                try await send(step, targets)
            } catch let refusal as NamedRefusal {
                guard let query else { throw refusal }
                return missing(query, find: NamedFind(.none, note: refusal.note, refused: true), frame: current)
            }
            if let last = targets.last { pointer = last }
            let pointForLine = query != nil ? targets.first : nil
            if let expect = step.expect {
                guard let recognize else { throw VNCUsageError("expect needs text recognition") }
                try await pace(step)
                let seen = try await waitFor(expect, recognize: recognize, refresh: refresh, refreshQuick: refreshQuick)
                guard seen.found else {
                    let reason = "STOPPED: sent, but the screen does not say \(VNCBatchReport.quotedText(expect))"
                    report(
                        VNCBatchReport.stepLine(
                            number: index + firstNumber, step: step, state: state, stopped: true, reason: reason,
                            point: pointForLine))
                    return VNCBatchOutcome(
                        completed: completed, stoppedAt: index, finalFrame: seen.frame, lastPointer: pointer)
                }
            }
            report(
                VNCBatchReport.stepLine(
                    number: index + firstNumber, step: step, state: state, stopped: false, point: pointForLine)
                    + (remark().map { ", \($0)" } ?? ""))
            completed += 1
            if let current { previousStepFrame = current }
            if index < steps.count - 1, step.expect == nil { try await pace(step) }
        }
        return VNCBatchOutcome(completed: completed, stoppedAt: nil, finalFrame: nil, lastPointer: pointer)
    }

    public struct SaysResolution: Sendable {
        public var decision: VNCSaysDecision
        public var frame: Framebuffer

        public init(decision: VNCSaysDecision, frame: Framebuffer) {
            self.decision = decision
            self.frame = frame
        }
    }

    /// Reads the screen until it says `text`, for about as long as a says step looks for its target.
    static func waitFor(
        _ text: String, recognize: (Framebuffer) async throws -> [OCRLine],
        refresh: () async throws -> Framebuffer, refreshQuick: (() async throws -> Framebuffer)?,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> (found: Bool, frame: Framebuffer) {
        let deadline = Date().addingTimeInterval(VNCSays.retrySeconds)
        var frame = try await refresh()
        var read: String?
        while true {
            let hash = FrameHash.shortHash(frame)
            if hash != read {
                read = hash
                if !VNCSays.matches(query: text, in: try await recognize(frame)).isEmpty { return (true, frame) }
            }
            if Date() >= deadline { return (false, frame) }
            try await Task.sleep(nanoseconds: 100_000_000)
            if let refreshQuick {
                frame = try await refreshQuick()
            } else {
                frame = try await refresh()
            }
        }
    }

    static func saysQuery(in step: VNCBatchStep) -> String? {
        for target in step.targets {
            if case .says(let text) = target { return text }
        }
        return nil
    }

    /// Reads the current screen for a says step, retries for about 2 s when nothing matches (only
    /// re-reading after the screen changed), and only OCRs the previous screen when several match.
    /// With `number` that one is taken, new or not. An ambiguous result holds every place, in the order it counts.
    public static func resolveSays(
        query: String, number: Int? = nil, frame: Framebuffer, previousFrame: Framebuffer?,
        recognize: (Framebuffer) async throws -> [OCRLine],
        refresh: () async throws -> Framebuffer,
        refreshQuick: (() async throws -> Framebuffer)? = nil,
        reviewExact: Bool = false,
        certainName: Bool = false,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> SaysResolution {
        var currentFrame = frame
        var lines = try await recognize(currentFrame)
        var matches = VNCSays.places(query: query, in: lines)
        // The menu may still be opening while the same words stand in the document behind it.
        func missing() -> Bool { number.map { VNCSays.pick($0, of: matches) == nil } ?? matches.isEmpty }
        func onlyAnOldMatch() -> Bool {
            guard number == nil, matches.count == 1, let previousFrame else { return false }
            let box = ObservedBox(ref: 0, text: "", confidence: 1,
                x: matches[0].x, y: matches[0].y, w: matches[0].w, h: matches[0].h)
            return !ScreenChange.materiallyChanged(before: previousFrame, after: currentFrame, box: box)
        }
        // One complete read is enough to try a fresh name lookup for a lone, already located web control.
        let tryName = certainName && number == nil && previousFrame == nil && matches.isEmpty
        if !tryName && (missing() || onlyAnOldMatch()) {
            let patience = missing() ? VNCSays.retrySeconds : VNCSays.staleSeconds
            let deadline = Date().addingTimeInterval(patience)
            var lastHash = FrameHash.shortHash(currentFrame)
            while Date() < deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                let sleepSeconds = min(0.1, remaining)
                try await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
                let next: Framebuffer
                if let refreshQuick {
                    next = try await refreshQuick()
                } else {
                    next = try await refresh()
                }
                let hash = FrameHash.shortHash(next)
                if hash == lastHash { continue }
                currentFrame = next
                lastHash = hash
                lines = try await recognize(currentFrame)
                matches = VNCSays.places(query: query, in: lines)
                if !missing() && !onlyAnOldMatch() { break }
            }
        }
        guard !matches.isEmpty else {
            return SaysResolution(decision: .none, frame: currentFrame)
        }
        if let number {
            let decision = VNCSays.pick(number, of: matches).map(VNCSaysDecision.found) ?? .ambiguous(matches)
            return SaysResolution(decision: decision, frame: currentFrame)
        }
        // OCR may have read only “4 hours ago” and missed “4 comments”. Check the page's names too.
        if matches.count == 1, !reviewExact || matches[0].exact || !query.allSatisfy(\.isNumber) {
            return SaysResolution(decision: .found(matches[0]), frame: currentFrame)
        }
        // A heading can be the one exact line above a longer link. Let accessibility account for both.
        if reviewExact { return SaysResolution(decision: .ambiguous(matches), frame: currentFrame) }
        let previousLines: [OCRLine]
        if let previousFrame {
            previousLines = try await recognize(previousFrame)
        } else {
            previousLines = []
        }
        let old = VNCSays.places(query: query, in: previousLines)
        var decision = VNCSays.choose(matches: matches, previous: old)
        // All of them, so that the numbers listed are the numbers a step may give.
        if case .ambiguous = decision { decision = .ambiguous(matches) }
        return SaysResolution(decision: decision, frame: currentFrame)
    }

    static func points(
        for step: VNCBatchStep, state: ObserveState?, width: Int, height: Int
    ) throws -> [VNCBatchPoint] {
        try step.targets.map { try point(for: $0, state: state, width: width, height: height) }
    }

    private static func point(
        for target: VNCBatchTarget, state: ObserveState?, width: Int, height: Int
    ) throws -> VNCBatchPoint {
        switch target {
        case .point(let x, let y):
            return VNCBatchPoint(x: x, y: y)
        case .ref(let ref):
            let box = try RefResolver.box(for: ref, in: state, endpoint: state?.endpoint ?? "")
            guard let state else { throw VNCStateError.noState("") }
            let resolved = try RefResolver.point(
                for: box, state: state, currentWidth: width, currentHeight: height)
            return VNCBatchPoint(x: resolved.x, y: resolved.y)
        case .says:
            throw VNCUsageError("says must be resolved before points")
        }
    }
}

/// Default pacing between batch steps: a short pause for the guest to take the input, longer for
/// typed text (guests take keystrokes in slower than they are sent) and slower still on a macOS
/// Screen Sharing guest.
public enum VNCBatchPacing {
    public static let baseSeconds = 0.2
    public static let macBaseSeconds = 0.4
    public static let perCharacterSeconds = 0.03
    public static let macPerCharacterSeconds = 0.04
    public static let capSeconds = 3.0

    public static func defaultWait(for step: VNCBatchStep, mac: Bool) -> Double {
        let base = mac ? macBaseSeconds : baseSeconds
        guard case .type(let text, _) = step.action else { return base }
        let perCharacter = mac ? macPerCharacterSeconds : perCharacterSeconds
        return min(capSeconds, base + perCharacter * Double(text.count))
    }
}
