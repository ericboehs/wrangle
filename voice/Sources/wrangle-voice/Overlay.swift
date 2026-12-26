import AppKit
import VoiceCore

/// The agent's drawing: circles, boxes, arrows and short labels over the screen, to show the user where something
/// is. A see-through window on each screen that clicks pass through, never key, on every space, below the panel's
/// level and kept out of the panel's area, and never in the agent's own pictures. It goes on the next request, when
/// the agent acts, whenever a question is up, when the user clicks or scrolls (it would stay behind over something
/// else), and `Drawing.seconds` after the last mark.
@MainActor
final class Overlay {
    private var windows: [NSWindow] = []
    /// Each mark drawn, with all it covers in top-left screen points and the layers that draw it.
    private var drawn: [(mark: Drawing.Placed, layers: [CALayer])] = []
    private var timer: Task<Void, Never>?
    private var monitor: Any?
    var showing: Bool { !windows.isEmpty }

    /// Ink: a warm red that reads on light and dark windows, with a pale edge.
    private static let ink = NSColor(srgbRed: 1, green: 0.27, blue: 0.18, alpha: 0.95)
    private static let edge = NSColor(white: 1, alpha: 0.75)

    /// Top-left screen coordinates, as the marks come.
    private static func flipped(_ rect: NSRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Where the panel is, or else where it would show: the middle of the top of the main screen. When it
    /// grows later, `avoid` takes away what it would touch.
    private static func keepOut(panel: NSRect) -> CGRect {
        guard let area = NSScreen.main?.visibleFrame else { return flipped(panel) }
        let band = NSRect(x: area.midX - 280, y: area.maxY - 130, width: 560, height: 130)
        return flipped(panel.isEmpty ? band : panel)
    }

    /// The panel moved or grew: any mark near its new frame goes at once, never left under or beside it.
    func avoid(panel: NSRect) {
        guard showing else { return }
        let frame = Self.flipped(panel)
        drawn.removeAll { mark in
            guard !Drawing.clear(mark.mark, of: frame) else { return false }
            mark.layers.forEach { $0.removeFromSuperlayer() }
            return true
        }
        if drawn.isEmpty { clear() }
    }

    /// Only that the user clicked, and where, or scrolled; nothing is kept.
    private func watch() {
        guard monitor == nil else { return }
        let since = ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            // A scroll still running out as the drawing came is no answer to it.
            let scrolled = event.type == .scrollWheel
            guard !scrolled || (abs(event.scrollingDeltaY) >= 1 && event.momentumPhase.isEmpty && event.timestamp > since + 0.5)
            else { return }
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.used(at: scrolled ? nil : point) }
        }
    }

    private func used(at point: NSPoint?) {
        guard let point else { return clear() }
        let gone = Drawing.gone(drawn.map(\.mark), clicked: Self.flipped(NSRect(origin: point, size: .zero)).origin)
        for (mark, goes) in zip(drawn, gone) where goes { mark.layers.forEach { $0.removeFromSuperlayer() } }
        drawn = zip(drawn, gone).filter { !$1 }.map(\.0)
        if drawn.isEmpty { clear() }
    }

    /// Adds to what is drawn, for a run that shows a few steps one call at a time: at most `Drawing.most` in all.
    /// Returns how many were drawn.
    func show(_ marks: [Mark], avoiding text: [CGRect] = [], panel: NSRect) -> Int {
        let screens = NSScreen.screens
        let placed = Drawing.placed(Array(marks.prefix(max(0, Drawing.most - drawn.count))),
                                    screens: screens.map { Self.flipped($0.frame) }, keepOut: Self.keepOut(panel: panel),
                                    taken: drawn.flatMap { [$0.mark.outline] + [$0.mark.labelFrame].compactMap { $0 } },
                                    text: text)
        guard !placed.isEmpty else { return 0 }
        var delay: CFTimeInterval = 0
        for screen in screens {
            let frame = Self.flipped(screen.frame)
            let here = placed.filter { frame.contains(CGPoint(x: $0.outline.midX, y: $0.outline.midY)) }
            guard !here.isEmpty else { continue }
            let window = windows.first { $0.frame == screen.frame } ?? Self.window(on: screen)
            for mark in here {
                draw(mark, in: window.contentView!.layer!, at: frame, delay: delay)
                delay += 0.35
            }
            window.orderFrontRegardless()
            if !windows.contains(window) { windows.append(window) }
        }
        watch()
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Drawing.seconds))
            guard !Task.isCancelled, let self else { return }
            self.clear()
        }
        return placed.count
    }

    func clear() {
        timer?.cancel()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for window in windows { window.orderOut(nil) }
        windows = []
        drawn = []
    }

    private static func window(on screen: NSScreen) -> NSWindow {
        let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        // Under the panel (.statusBar) always, and never focused or clicked.
        window.level = .floating
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // The agent's pictures show the app in front and the menu bar only, never this app's windows, so the
        // drawing is never in them. A person sharing their screen still sees it.
        window.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        window.contentView = view
        return window
    }

    // MARK: Drawing by hand

    /// A rect in the window's layer, which has its origin at the bottom left of the screen.
    private func local(_ rect: CGRect, _ screen: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func local(_ point: CGPoint, _ screen: CGRect) -> CGPoint {
        CGPoint(x: point.x - screen.minX, y: screen.maxY - point.y)
    }

    private func draw(_ mark: Drawing.Placed, in layer: CALayer, at screen: CGRect, delay: CFTimeInterval) {
        let before = layer.sublayers?.count ?? 0
        defer { drawn.append((mark, Array((layer.sublayers ?? []).dropFirst(before)))) }
        let outline = local(mark.outline, screen)
        var seed = UInt64(abs(Int(mark.outline.minX * 31 + mark.outline.minY * 17))) | 1
        let path: CGPath? = switch mark.shape {
        case .circle: Self.loop(around: outline, seed: &seed)
        case .box: Drawing.box(outline)
        case .arrow: mark.tail.map { Self.arrow(from: local($0, screen), to: outline, seed: &seed) }
        case .label: nil
        }
        if let path {
            // A pale edge under the ink keeps it visible on dark and busy windows.
            for (color, width) in [(Self.edge, 8.0), (Self.ink, 4.5)] {
                let stroke = CAShapeLayer()
                stroke.path = path
                stroke.fillColor = nil
                stroke.strokeColor = color.cgColor
                stroke.lineWidth = width
                stroke.lineCap = .round
                stroke.lineJoin = .round
                stroke.strokeEnd = 1
                layer.addSublayer(stroke)
                let grow = CABasicAnimation(keyPath: "strokeEnd")
                grow.fromValue = 0
                grow.toValue = 1
                grow.duration = 0.5
                grow.beginTime = CACurrentMediaTime() + delay
                grow.fillMode = .backwards
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                stroke.add(grow, forKey: "draw")
            }
        }
        if let frame = mark.labelFrame { write(mark.label, in: local(frame, screen), on: layer, delay: delay + 0.3) }
    }

    /// Text only, no box behind it: the ink colour with a pale halo.
    private func write(_ text: String, in frame: CGRect, on layer: CALayer, delay: CFTimeInterval) {
        let label = CATextLayer()
        let font = NSFont(name: "Chalkboard SE Bold", size: 20) ?? .systemFont(ofSize: 20, weight: .heavy)
        label.string = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: Self.ink,
            .strokeColor: Self.edge, .strokeWidth: -3,
        ])
        label.alignmentMode = .center
        label.frame = frame
        label.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        label.shadowColor = NSColor.white.cgColor
        label.shadowOpacity = 0.9
        label.shadowRadius = 2
        label.shadowOffset = .zero
        layer.addSublayer(label)
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = 0.25
        appear.beginTime = CACurrentMediaTime() + delay
        appear.fillMode = .backwards
        label.add(appear, forKey: "appear")
    }

    /// A little unsteadiness, the same each time for the same place.
    private static func wobble(_ seed: inout UInt64, _ amount: CGFloat) -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (CGFloat(seed >> 33) / CGFloat(UInt32.max) - 0.5) * 2 * amount
    }

    /// An ellipse drawn in one stroke that goes a little past where it began, like a pen circling.
    private static func loop(around rect: CGRect, seed: inout UInt64) -> CGPath {
        let path = CGMutablePath()
        let start = CGFloat.pi * 0.62 + wobble(&seed, 0.2)
        let turn = CGFloat.pi * 2.18
        let phase = wobble(&seed, 3)
        let steps = 72
        for step in 0...steps {
            let t = start - turn * CGFloat(step) / CGFloat(steps)
            let grow = 1 + 0.035 * sin(3 * t + phase) + 0.06 * CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: rect.midX + rect.width / 2 * grow * cos(t), y: rect.midY + rect.height / 2 * grow * sin(t))
            step == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        return path
    }

    /// A gently curved shaft that stops short of the target, and an open head.
    private static func arrow(from tail: CGPoint, to target: CGRect, seed: inout UInt64) -> CGPath {
        let centre = CGPoint(x: target.midX, y: target.midY)
        let length = hypot(centre.x - tail.x, centre.y - tail.y)
        let ux = (centre.x - tail.x) / length, uy = (centre.y - tail.y) / length
        // Stop at the edge of the target, plus a gap.
        let reach = min(abs(target.width / 2 / max(abs(ux), 0.01)), abs(target.height / 2 / max(abs(uy), 0.01))) + 6
        let tip = CGPoint(x: centre.x - ux * reach, y: centre.y - uy * reach)
        let bend = 0.12 * length + wobble(&seed, 4)
        let control = CGPoint(x: (tail.x + tip.x) / 2 - uy * bend, y: (tail.y + tip.y) / 2 + ux * bend)
        let path = CGMutablePath()
        path.move(to: tail)
        path.addQuadCurve(to: tip, control: control)
        // The head follows the shaft's last direction.
        let hx = tip.x - control.x, hy = tip.y - control.y
        let angle = atan2(hy, hx)
        for side in [-1.0, 1.0] {
            let a = angle + CGFloat.pi * (1 - 0.17 * side)
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x + 18 * cos(a), y: tip.y + 18 * sin(a)))
        }
        return path
    }
}
