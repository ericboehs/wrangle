// A watcher's overlay: a transparent, click-through window above everything that draws a ripple
// where Wrangle clicks or presses and a caption of the keys and text it types. Purely visual; it
// never posts input. Events arrive one per line on a FIFO:
//
//   click X Y          ripple at a screen point (top-left origin, like CGEvent/AX)
//   move X Y [MS]      the agent's own pointer jumps there, or glides over MS; it fades out
//                      after 5s without a move, and your real cursor never moves
//   press X Y          a press by accessibility, with no mouse: the agent's pointer jumps there,
//                      ripples and fades after 1s
//   rest               the agent's pointer fades out now, or once its last ripple has gone
//   keys TEXT          caption at the bottom of the screen, e.g. "⏎ Return" or "final.txt"
//   scroll up|down     an animated mouse beside the pointer while the page scrolls
//   hud A || B || C    a panel in the top-right corner with these lines, kept until the next hud
//                      line (an empty hud hides it); the first line is the title, "## NAME" a
//                      section, "label<TAB>value" an aligned row, "~ text" a dim footnote
//
// With WRANGLE_OVERLAY_CURSOR=1 it also draws an arrow wherever the cursor is. A VM's window
// (Tart) shows the host's cursor, not the guest's, so a watcher would otherwise see the click
// ripples land but never the pointer that goes to them. Off by default: on a Mac whose real
// cursor is visible it would draw a second one.
//
//   overlay FIFO_PATH
import Cocoa

final class OverlayView: NSView {
    // One view per screen. `origin` is the screen's top-left in global (CGEvent/AX) coordinates;
    // every event arrives in global coordinates and is drawn wherever it falls on this screen.
    var origin = CGPoint.zero
    // Where the agent last pointed, shared by every screen: the caption and the panel appear on the
    // screen that holds it (the main screen until the first move or click).
    static var focus: CGPoint?

    func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }

    var focused: Bool {
        guard let focus = Self.focus else { return origin == .zero }
        return NSRect(origin: origin, size: bounds.size).contains(focus)
    }

    struct Ripple { let point: CGPoint; let start: TimeInterval }
    var ripples: [Ripple] = []
    var caption: String?
    var captionUntil: TimeInterval = 0
    var timer: Timer?
    var cursor: CGPoint?
    var hud: [String] = []
    var scrollDown = true
    var scrollUntil: TimeInterval = 0
    static let scrollSeconds = 1.0
    let hudFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let hudTitleFont = NSFont.systemFont(ofSize: 15, weight: .bold)
    var cursorTimer: Timer?

    // The agent's own pointer: a blue Mac arrow with a blue light beneath it, drawn here so the
    // user's cursor is never taken. It goes from where it was to each target and fades away
    // after agentIdleSeconds without a move.
    var agentFrom = CGPoint.zero
    var agentTo: CGPoint?
    var agentStart: TimeInterval = 0
    var agentDuration: TimeInterval = 0.35
    var agentLastMove: TimeInterval = -100
    static let agentIdleSeconds = 5.0
    var agentIdle = OverlayView.agentIdleSeconds
    static let agentFadeSeconds = 0.4

    static let rippleSeconds = 0.6
    static let captionSeconds = 1.8
    let font = NSFont.monospacedSystemFont(ofSize: 30, weight: .semibold)

    override var isFlipped: Bool { true }  // top-left origin, the same as CGEvent and AX frames

    func click(_ point: CGPoint) {
        var start = ProcessInfo.processInfo.systemUptime
        if let target = agentTo, hypot(point.x - target.x, point.y - target.y) <= 4 {
            start = max(start, agentStart + agentDuration)
        }
        ripples.append(Ripple(point: point, start: start))
        animate()
    }

    func keys(_ text: String) {
        caption = text.count > 60 ? String(text.prefix(57)) + "…" : text
        captionUntil = ProcessInfo.processInfo.systemUptime + Self.captionSeconds
        animate()
    }

    // Follows the real cursor, wherever it is moved from (a glide, a click, a drag).
    func followCursor() {
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self, let global = CGEvent(source: nil)?.location else { return }
            let point = self.local(global)
            guard point != self.cursor else { return }
            self.cursor = point
            self.needsDisplay = true
        }
    }

    // The system's own arrow (NSCursor.arrow), placed by its hot spot, so it looks like the Mac's
    // pointer. The view is flipped, so the image is drawn with respectFlipped.
    func drawCursor(at point: CGPoint) {
        let cursor = NSCursor.arrow
        let image = cursor.image
        let origin = NSPoint(x: point.x - cursor.hotSpot.x, y: point.y - cursor.hotSpot.y)
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: nil)
    }

    func moveAgent(to target: CGPoint, milliseconds: Double, idle: TimeInterval = OverlayView.agentIdleSeconds) {
        let now = ProcessInfo.processInfo.systemUptime
        let visible = agentOpacity(now) > 0.01
        // A hidden pointer that glides reappears a short way up and left of the target rather than flying in
        // from wherever it last vanished.
        agentFrom = milliseconds <= 0 ? target : visible ? agentPosition(now) : CGPoint(x: target.x - 40, y: target.y - 28)
        agentTo = target
        agentIdle = idle
        agentStart = now
        agentDuration = min(max(milliseconds, 0), 2000) / 1000
        agentLastMove = now
        animate()
    }

    // The user's own cursor is back: no second pointer beside it. The last click may still be landing.
    func restAgent() {
        let now = ProcessInfo.processInfo.systemUptime
        let landed = max(now, (ripples.map(\.start).max() ?? -100) + Self.rippleSeconds)
        agentLastMove = min(agentLastMove, landed - agentDuration - agentIdle)
        animate()
    }

    func agentPosition(_ now: TimeInterval) -> CGPoint {
        guard let to = agentTo else { return agentFrom }
        let t = min(max((now - agentStart) / max(agentDuration, 0.001), 0), 1)
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        return CGPoint(x: agentFrom.x + (to.x - agentFrom.x) * eased, y: agentFrom.y + (to.y - agentFrom.y) * eased)
    }

    // Seconds idle are counted from when the glide ended, not when it began.
    func agentOpacity(_ now: TimeInterval) -> CGFloat {
        guard agentTo != nil else { return 0 }
        let idle = now - (agentLastMove + agentDuration)
        if idle < agentIdle { return 1 }
        return CGFloat(max(0, 1 - (idle - agentIdle) / Self.agentFadeSeconds))
    }

    // The macOS arrow's proportions (tall, slim head, notched tail), tip at the point, filled system
    // blue with a white rim, over a pooled blue under-glow and a small dark contact shadow.
    func drawAgent(at tip: CGPoint, opacity: CGFloat) {
        let scale: CGFloat = 1.25
        let outline: [(CGFloat, CGFloat)] = [(0, 0), (0, 17.5), (4.1, 13.6), (6.9, 20.2), (10, 18.9), (7.3, 12.5), (13.1, 12.5)]
        let arrow = NSBezierPath()
        for (index, (x, y)) in outline.enumerated() {
            let point = NSPoint(x: tip.x + x * scale, y: tip.y + y * scale)
            index == 0 ? arrow.move(to: point) : arrow.line(to: point)
        }
        arrow.close()
        arrow.lineJoinStyle = .round
        let blue = NSColor(srgbRed: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0, alpha: 1)
        NSGraphicsContext.saveGraphicsState()
        // Two glow passes, wide then tight, pooled a little below the arrow (the view is flipped,
        // so a positive height in the shadow offset moves it up; negative moves it down).
        for (blur, alpha, drop) in [(CGFloat(14), CGFloat(0.55), CGFloat(-7)), (CGFloat(6), CGFloat(0.85), CGFloat(-3))] {
            let glow = NSShadow()
            glow.shadowColor = blue.withAlphaComponent(alpha * opacity)
            glow.shadowBlurRadius = blur
            glow.shadowOffset = NSSize(width: 0, height: drop)
            glow.set()
            blue.withAlphaComponent(opacity).setFill()
            arrow.fill()
        }
        let contact = NSShadow()
        contact.shadowColor = NSColor.black.withAlphaComponent(0.35 * opacity)
        contact.shadowBlurRadius = 1.5
        contact.shadowOffset = NSSize(width: 0, height: -1)
        contact.set()
        blue.withAlphaComponent(opacity).setFill()
        arrow.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(opacity).setStroke()
        arrow.lineWidth = 1.6
        arrow.stroke()
    }

    func scrolled(down: Bool) {
        scrollDown = down
        scrollUntil = ProcessInfo.processInfo.systemUptime + Self.scrollSeconds
        animate()
    }

    // Three chevrons beside the pointer, travelling the way the page scrolls and fading as they go.
    func drawScrollMouse(near point: CGPoint, now: TimeInterval, fade: CGFloat) {
        let x = point.x + 30, y = point.y + 34
        let direction: CGFloat = scrollDown ? 1 : -1
        let phase = CGFloat(((now - scrollUntil + Self.scrollSeconds) * 2.5).truncatingRemainder(dividingBy: 1))
        for index in 0..<3 {
            let step = (CGFloat(index) + phase) / 3  // 0 at the start of the run, 1 at its end
            let center = CGPoint(x: x, y: y + direction * (step * 26 - 13))
            drawChevron(at: center, fade: fade * sin(step * .pi))
        }
    }

    func drawChevron(at center: CGPoint, fade: CGFloat) {
        let chevron = NSBezierPath()
        let flip: CGFloat = scrollDown ? 1 : -1  // the view is flipped: +y points down the screen
        chevron.move(to: NSPoint(x: center.x - 8, y: center.y - 4 * flip))
        chevron.line(to: NSPoint(x: center.x, y: center.y + 4 * flip))
        chevron.line(to: NSPoint(x: center.x + 8, y: center.y - 4 * flip))
        chevron.lineWidth = 5
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        NSColor.black.withAlphaComponent(fade).setStroke()
        chevron.stroke()
        chevron.lineWidth = 2.5
        NSColor.white.withAlphaComponent(fade).setStroke()
        chevron.stroke()
    }

    func animate() {
        needsDisplay = true
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
    }

    func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        ripples.removeAll { now - $0.start > Self.rippleSeconds }
        if now > captionUntil { caption = nil }
        needsDisplay = true
        if ripples.isEmpty && caption == nil && now > scrollUntil && agentOpacity(now) <= 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        let now = ProcessInfo.processInfo.systemUptime
        // Freefall's landing ripple, in blue: one thin ring that grows and fades, no fill.
        let blue = NSColor(srgbRed: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0, alpha: 1)
        for ripple in ripples where now >= ripple.start {
            let t = min(max((now - ripple.start) / Self.rippleSeconds, 0), 1)
            let radius = 13 * (0.4 + 1.2 * t)
            let rect = NSRect(x: ripple.point.x - radius, y: ripple.point.y - radius, width: radius * 2, height: radius * 2)
            let ring = NSBezierPath(ovalIn: rect)
            blue.withAlphaComponent(0.7 * (1 - t)).setStroke()
            ring.lineWidth = 2
            ring.stroke()
            // A small dot marks the exact point for the first instant.
            if t < 0.3 {
                blue.withAlphaComponent(0.9 * (1 - t / 0.3)).setFill()
                NSBezierPath(ovalIn: NSRect(x: ripple.point.x - 3, y: ripple.point.y - 3, width: 6, height: 6)).fill()
            }
        }
        if let caption, focused {
            let fade = min(max((captionUntil - now) / 0.3, 0), 1)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.white.withAlphaComponent(fade)
            ]
            let size = (caption as NSString).size(withAttributes: attributes)
            let box = NSRect(x: (bounds.width - size.width) / 2 - 24, y: bounds.height - 150 - size.height,
                             width: size.width + 48, height: size.height + 24)
            NSColor(white: 0.08, alpha: 0.82 * fade).setFill()
            NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
            (caption as NSString).draw(at: NSPoint(x: box.minX + 24, y: box.minY + 12), withAttributes: attributes)
        }
        if focused { drawHud() }
        if now < scrollUntil {
            let fade = CGFloat(min(max((scrollUntil - now) / 0.3, 0), 1))
            let agentShown = agentOpacity(now) > 0.01
            let anchor = agentShown ? agentPosition(now) :
                (cursor ?? CGEvent(source: nil).map { local($0.location) } ?? CGPoint(x: bounds.midX, y: bounds.midY))
            drawScrollMouse(near: anchor, now: now, fade: fade)
        }
        if let cursor { drawCursor(at: cursor) }
        let opacity = agentOpacity(now)
        if opacity > 0 { drawAgent(at: agentPosition(now), opacity: opacity) }
    }

    // At most hudWidth wide: long values wrap, so the panel grows taller rather than covering the page.
    // Line kinds: the first is the title; "## NAME" a section header; "label<TAB>value" an aligned
    // row (label dim, value bright); "~ text" a dim footnote; anything else plain.
    let hudWidth: CGFloat = 300
    let hudLabelWidth: CGFloat = 82

    struct HudRow { let label: NSAttributedString?; let text: NSAttributedString; let gapBefore: CGFloat }

    func hudRows() -> [HudRow] {
        let dim = NSColor(white: 0.62, alpha: 1)
        let bright = NSColor(white: 0.94, alpha: 1)
        let accent = NSColor(srgbRed: 0x5A / 255.0, green: 0xB0 / 255.0, blue: 0xFF / 255.0, alpha: 1)
        let small = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let header = NSFont.systemFont(ofSize: 10, weight: .semibold)
        func text(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .kern: kern])
        }
        return hud.enumerated().map { index, line in
            if index == 0 { return HudRow(label: nil, text: text(line, hudTitleFont, .white), gapBefore: 0) }
            if line.hasPrefix("## ") {
                return HudRow(label: nil, text: text(String(line.dropFirst(3)).uppercased(), header, accent, kern: 1.2),
                              gapBefore: 8)
            }
            if line.hasPrefix("~ ") { return HudRow(label: nil, text: text(String(line.dropFirst(2)), small, dim), gapBefore: 2) }
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                return HudRow(label: text(parts[0], hudFont, dim), text: text(parts[1], hudFont, bright), gapBefore: 0)
            }
            return HudRow(label: nil, text: text(line, hudFont, bright), gapBefore: 0)
        }
    }

    func drawHud() {
        guard !hud.isEmpty else { return }
        let rows = hudRows()
        let measure = { (row: HudRow) -> NSSize in
            let width = row.label == nil ? self.hudWidth : self.hudWidth - self.hudLabelWidth
            return row.text.boundingRect(with: NSSize(width: width, height: 1000),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        }
        let sizes = rows.map(measure)
        let widths = zip(rows, sizes).map { ceil($1.width) + ($0.label == nil ? 0 : hudLabelWidth) }
        let width = min(hudWidth, widths.max() ?? 0) + 32
        let height = zip(rows, sizes).reduce(CGFloat(0)) { $0 + $1.0.gapBefore + ceil($1.1.height) + 3 } + 22
        let box = NSRect(x: bounds.width - width - 18, y: 124, width: width, height: height)
        NSColor(white: 0.06, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
        // A thin accent bar on the left edge, Freefall blue.
        NSColor(srgbRed: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: NSRect(x: box.minX, y: box.minY + 10, width: 4, height: box.height - 20),
                     xRadius: 2, yRadius: 2).fill()
        var y = box.minY + 11
        for (row, size) in zip(rows, sizes) {
            y += row.gapBefore
            var x = box.minX + 16
            if let label = row.label {
                label.draw(at: NSPoint(x: x, y: y))
                x += hudLabelWidth
            }
            let available = row.label == nil ? hudWidth : hudWidth - hudLabelWidth
            row.text.draw(with: NSRect(x: x, y: y, width: available, height: ceil(size.height)),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
            y += ceil(size.height) + 3
        }
    }

    func handle(_ line: String) {
        if ProcessInfo.processInfo.environment["WRANGLE_OVERLAY_DEBUG"] == "1" {
            FileHandle.standardError.write("overlay: \(line)\n".data(using: .utf8)!)
        }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard let kind = parts.first else { return }
        let rest = parts.count > 1 ? parts[1] : ""
        switch kind {
        case "click":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            if numbers.count >= 2 {
                Self.focus = CGPoint(x: numbers[0], y: numbers[1])
                click(local(CGPoint(x: numbers[0], y: numbers[1])))
            }
        case "move":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            if numbers.count >= 2 {
                Self.focus = CGPoint(x: numbers[0], y: numbers[1])
                moveAgent(to: local(CGPoint(x: numbers[0], y: numbers[1])), milliseconds: numbers.count > 2 ? numbers[2] : 0)
                needsDisplay = true // the caption and panel may move to this screen
            }
        case "press":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            if numbers.count >= 2 {
                let point = CGPoint(x: numbers[0], y: numbers[1])
                Self.focus = point
                moveAgent(to: local(point), milliseconds: 0, idle: 1)
                click(local(point))
                needsDisplay = true
            }
        case "rest":
            restAgent()
        case "keys":
            keys(rest)
        case "scroll":
            scrolled(down: rest != "up")
        case "hud":
            hud = rest.isEmpty ? [] : rest.components(separatedBy: " || ")
            needsDisplay = true
        default:
            break
        }
    }
}

let fifo = CommandLine.arguments.dropFirst().first ?? ProcessInfo.processInfo.environment["WRANGLE_OVERLAY_FIFO"] ??
    FileManager.default.temporaryDirectory.appendingPathComponent("wrangle-overlay.fifo").path
guard mkfifo(fifo, 0o600) == 0 || errno == EEXIST else { exit(1) }
let descriptor = open(fifo, O_RDWR | O_NONBLOCK | O_NOFOLLOW)
var info = stat()
guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(),
      info.st_mode & S_IFMT == S_IFIFO else { exit(1) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// One click-through window per screen. Cocoa counts y up from the main screen's bottom edge; the
// events count it down from its top, so each view's origin is converted once here.
let mainHeight = NSScreen.screens.first!.frame.maxY
var views: [OverlayView] = []
for screen in NSScreen.screens {
    let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.ignoresMouseEvents = true
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    window.hasShadow = false
    let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
    view.origin = CGPoint(x: screen.frame.minX, y: mainHeight - screen.frame.maxY)
    window.contentView = view
    window.setFrame(screen.frame, display: true)
    window.orderFrontRegardless()
    if ProcessInfo.processInfo.environment["WRANGLE_OVERLAY_CURSOR"] == "1" { view.followCursor() }
    views.append(view)
}

// Keep both ends open so short-lived writers can come and go without an EOF loop.
let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
let idle = Double(ProcessInfo.processInfo.environment["WRANGLE_OVERLAY_IDLE"] ?? "") ?? 900
let idleTimer = DispatchSource.makeTimerSource(queue: .main)
func resetIdleTimer() {
    if idle > 0 { idleTimer.schedule(deadline: .now() + idle) }
}
idleTimer.setEventHandler { app.terminate(nil) }
resetIdleTimer()
idleTimer.resume()
var pending = Data()
source.setEventHandler {
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = read(descriptor, &buffer, buffer.count)
    guard count > 0 else { return }
    pending.append(contentsOf: buffer.prefix(count))
    while let end = pending.firstIndex(of: 10) {
        let line = String(decoding: pending[..<end], as: UTF8.self)
        resetIdleTimer()
        views.forEach { $0.handle(line) }
        pending.removeSubrange(...end)
    }
}
source.resume()
app.run()
