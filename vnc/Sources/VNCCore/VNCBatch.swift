import CoreFoundation
import Foundation

/// One target of a batch step: a ref from the last observe, or framebuffer pixels.
public enum VNCBatchTarget: Equatable, Sendable {
    case ref(Int)
    case point(Int, Int)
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

    public init(action: VNCBatchAction, wait: Double? = nil) {
        self.action = action
        self.wait = wait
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
}

public enum VNCBatch {
    public static let maxSteps = 16
    public static let maxWait: Double = 5

    /// Parses and validates the whole JSON batch without touching the connection. Any unknown
    /// field or action, missing field, bad value or bad key combo is a usage error.
    public static func parse(_ json: String, asciiOnly: Bool) throws -> [VNCBatchStep] {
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
            try parseStep(item, number: index + 1, asciiOnly: asciiOnly)
        }
    }

    private static func parseStep(_ item: Any, number: Int, asciiOnly: Bool) throws -> VNCBatchStep {
        guard let fields = item as? [String: Any] else {
            throw VNCUsageError("step \(number): must be an object")
        }
        guard let actionName = fields["action"] as? String else {
            throw VNCUsageError("step \(number): missing field \"action\"")
        }
        let allowed: Set<String>
        switch actionName {
        case "click":
            allowed = ["action", "ref", "x", "y", "button", "count", "wait"]
        case "type":
            allowed = ["action", "text", "wait"]
        case "key":
            allowed = ["action", "key", "wait"]
        case "scroll":
            allowed = ["action", "ref", "x", "y", "dy", "dx", "wait"]
        case "drag":
            allowed = [
                "action", "from_ref", "to_ref", "from_x", "from_y", "to_x", "to_y", "wait",
            ]
        default:
            throw VNCUsageError("step \(number): unknown action \(actionName.inspectable)")
        }
        for key in fields.keys where !allowed.contains(key) {
            throw VNCUsageError("step \(number): unknown field \(key.inspectable)")
        }
        let wait = try optionalDouble(fields["wait"], "wait", step: number, range: 0...maxWait)

        let action: VNCBatchAction
        switch actionName {
        case "click":
            let target = try parseTarget(fields, ref: "ref", x: "x", y: "y", step: number, required: true)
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
            let runs = try VNCInput.splitTypeText(text, asciiOnly: asciiOnly)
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
            let target = try parseTarget(fields, ref: "ref", x: "x", y: "y", step: number, required: true)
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
        return VNCBatchStep(action: action, wait: wait)
    }

    /// Parses a ref or an x/y pair; `required` is true for actions that always need a target.
    private static func parseTarget(
        _ fields: [String: Any], ref: String?, x: String?, y: String?, step: Int, required: Bool
    ) throws -> VNCBatchTarget {
        let hasRef = ref != nil && fields[ref!] != nil
        let hasX = x != nil && fields[x!] != nil
        let hasY = y != nil && fields[y!] != nil
        if hasRef && (hasX || hasY) {
            throw VNCUsageError("step \(step): takes either \(ref!) or \(x!)/\(y!), not both")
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
        let names = [ref, x, y].compactMap { $0 }.joined(separator: "/")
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
        number: Int, step: VNCBatchStep, state: ObserveState?, stopped: Bool
    ) -> String {
        let status = stopped ? "STOPPED: the screen changed there; look again" : "ok"
        return "step \(number) \(describe(step, state: state)) \(status)"
    }

    public static func batchLine(completed: Int, total: Int) -> String {
        "batch   \(completed) of \(total) done"
    }

    public static func describe(_ step: VNCBatchStep, state: ObserveState?) -> String {
        switch step.action {
        case .click(let target, _, _):
            return "click \(label(target, state: state))"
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
}

/// Runs the validated steps in order: refreshes and compares before every later ref step, sends
/// through the caller's closures, and stops before a step whose target changed. Pure apart from
/// those closures, so ordering and stopping can be unit-tested with a replay transport.
public enum VNCBatchRunner {
    public static func run(
        steps: [VNCBatchStep],
        baseline: Framebuffer,
        state: ObserveState?,
        lastPointer: VNCBatchPoint?,
        send: (VNCBatchStep, [VNCBatchPoint]) async throws -> Void,
        refresh: () async throws -> Framebuffer,
        pace: (VNCBatchStep) async throws -> Void,
        report: (String) -> Void
    ) async throws -> VNCBatchOutcome {
        var completed = 0
        var pointer = lastPointer
        for (index, step) in steps.enumerated() {
            if index > 0, step.usesRef {
                let current = try await refresh()
                let changed = step.refs.contains { ref in
                    guard let box = state?.refs.first(where: { $0.ref == ref }) else { return false }
                    return ScreenChange.materiallyChanged(before: baseline, after: current, box: box)
                }
                if changed {
                    report(VNCBatchReport.stepLine(number: index + 1, step: step, state: state, stopped: true))
                    return VNCBatchOutcome(
                        completed: completed, stoppedAt: index, finalFrame: current, lastPointer: pointer)
                }
            }
            let targets = try points(
                for: step, state: state, width: baseline.width, height: baseline.height)
            try await send(step, targets)
            if let last = targets.last { pointer = last }
            report(VNCBatchReport.stepLine(number: index + 1, step: step, state: state, stopped: false))
            completed += 1
            if index < steps.count - 1 { try await pace(step) }
        }
        return VNCBatchOutcome(completed: completed, stoppedAt: nil, finalFrame: nil, lastPointer: pointer)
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
