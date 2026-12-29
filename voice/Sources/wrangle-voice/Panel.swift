import AppKit
import VoiceCore

/// The app's icon and a bubble beside it with what it says: that it listens, what runs, an answer, or a question.
/// A dot on the icon tells which: red while it listens, orange with a question. Only the app's own question has
/// the two buttons below it; no words of an agent can bring those. Only while they are up does it take
/// clicks, and only the user's own. Never key, and never in the agent's pictures (they hold only the app in front and
/// the menu bar).
final class Panel: NSPanel {
    enum Style {
        case listening, working, paused, ask, done, failure, agent

        var dot: NSColor? {
            switch self {
            case .listening: .systemRed
            case .ask: .systemOrange
            default: nil
            }
        }
        var sign: (name: String, color: NSColor)? {
            switch self {
            case .done: ("checkmark", .systemGreen)
            case .failure: ("exclamationmark.triangle.fill", .systemRed)
            default: nil
            }
        }
        var works: Bool { self == .working || self == .agent }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static let markSize: CGFloat = 42
    /// Lighter than the app's words, but easy to read on a bubble that lets some of the screen through.
    private static let quiet = NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.78) : NSColor(white: 0, alpha: 0.66)
    }
    /// Around the icon, for the dot and the hat.
    private static let room: CGFloat = 4
    private static let dotSize: CGFloat = 13

    private let mark = NSImageView()
    private let dot = CALayer()
    private let hat = CALayer()
    private var lift: CGFloat = 0
    private let name = NSTextField(labelWithString: "")
    private let sign = NSImageView()
    private let words = NSTextField(wrappingLabelWithString: "")
    private let more = NSTextField(wrappingLabelWithString: "")
    private let dots = Dots()
    private let meter = Meter()
    private let yes = Key(filled: true), no = Key(filled: false)
    private let keys = NSStackView()
    private let text = NSStackView()
    private let bubble = Balloon()
    private let whole = NSStackView()

    private var showing = 0
    private var now = (style: Style.done, words: "", more: "", yes: String?.none)
    /// What an agent said, or what came of a request. It stands in the bubble while the app has nothing else to say.
    private var said: Said?
    /// Where the panel now is, each time it is shown: the agent's drawing gives way to it.
    var placed: (NSRect) -> Void = { _ in }
    /// The user clicked Yes or No.
    var answered: (_ yes: Bool) -> Void = { _ in }
    /// An answer is up, for Esc to put away.
    var answers: Bool { isVisible && said != nil }

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        name.font = .systemFont(ofSize: 12, weight: .semibold)
        name.textColor = Self.quiet
        name.lineBreakMode = .byTruncatingTail
        more.font = .systemFont(ofSize: 12)
        more.textColor = Self.quiet
        sign.symbolConfiguration = .init(pointSize: 12, weight: .bold)
        words.cell?.truncatesLastVisibleLine = true
        for label in [words, more] {
            label.preferredMaxLayoutWidth = Talk.textWidth
            label.isSelectable = false
        }
        let line = NSStackView(views: [sign, words, dots, meter])
        line.spacing = 7
        line.alignment = .centerY
        yes.pressed = { [weak self] in self?.answered(true) }
        no.pressed = { [weak self] in self?.answered(false) }
        keys.setViews([yes, no], in: .leading)
        keys.spacing = 8
        text.setViews([name, line, more, keys], in: .leading)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.setCustomSpacing(9, after: more)
        text.setCustomSpacing(9, after: line)
        text.wantsLayer = true
        text.layer?.zPosition = 2
        bubble.hold(text, in: NSEdgeInsets(top: 11, left: 15, bottom: 12, right: 16))

        whole.setViews([emblem(), bubble], in: .leading)
        whole.orientation = .horizontal
        whole.alignment = .top
        whole.spacing = 6
        whole.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 14)
        contentView = whole
        text.widthAnchor.constraint(lessThanOrEqualToConstant: Talk.textWidth + 60).isActive = true
    }

    private func emblem() -> NSView {
        let size = Self.markSize, room = Self.room
        let view = NSView()
        view.wantsLayer = true
        mark.image = Self.picture("HudBase") ?? NSApp?.applicationIconImage
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mark)
        // At the lower right corner, a little over the edge, with a pale rim to stand out from any window.
        dot.frame = CGRect(x: size + 2 * room - Self.dotSize, y: 0, width: Self.dotSize, height: Self.dotSize)
        dot.cornerRadius = Self.dotSize / 2
        dot.borderWidth = 2
        dot.borderColor = .white
        dot.zPosition = 2
        view.layer?.addSublayer(dot)
        // The hat is its own picture over the window, so it can move. It turns about its brim.
        if Self.picture("HudBase") != nil, let picture = Self.picture("HudHat") {
            hat.contents = picture
            hat.anchorPoint = CGPoint(x: 0.59, y: 0.63)
            hat.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            hat.position = CGPoint(x: room + size * 0.59, y: room + size * 0.63)
            hat.zPosition = 1
            view.layer?.addSublayer(hat)
        }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: size + 2 * room),
            view.heightAnchor.constraint(equalToConstant: size + 2 * room),
            mark.widthAnchor.constraint(equalToConstant: size), mark.heightAnchor.constraint(equalToConstant: size),
            mark.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        return view
    }

    /// The app's own words. Without any, an answer that is up shows, or while it listens only the sound bars.
    /// `yes`: what answers a question.
    func show(_ style: Style, _ words: String = "", more: String = "", yes: String? = nil) {
        now = (style, brief(words), brief(more), yes)
        render()
    }

    /// An answer, or what came of a request: it takes the place of the one before.
    func say(_ said: Said) {
        self.said = said
        render()
    }

    /// Takes the answer away, at once: something is about to click, or a question goes up.
    func unsay() {
        guard said != nil else { return }
        said = nil
        if isVisible, alphaValue == 1 { render() }
    }

    var device: String? {
        didSet { if device != oldValue, isVisible { render() } }
    }

    private func render() {
        showing += 1
        // Never an answer beside a question, or over what runs.
        let answer = now.words.isEmpty || now.style == .done || now.style == .failure ? said : nil
        let ask = now.style == .ask
        let signed = answer.map { $0.failed ? Style.failure : $0.agent ? nil : .done } ?? (answer == nil ? now.style : nil)
        // An agent's name, or that it failed; "Agent says" goes without saying.
        let author = answer.map { $0.agent && $0.title != Said.usual ? $0.title : "" } ?? ""
        name.stringValue = [device ?? "", author].filter { !$0.isEmpty }.joined(separator: " · ")
        name.isHidden = name.stringValue.isEmpty
        let color: NSColor = now.style.works || now.style == .paused ? Self.quiet : .labelColor
        words.font = .systemFont(ofSize: 15, weight: ask ? .semibold : .regular)
        words.textColor = color
        if let markdown = answer?.markdown {
            words.attributedStringValue = Self.styled(markdown, color: color)
        } else {
            words.stringValue = answer?.title ?? now.words
            // The dots beside them say that it goes on.
            if now.style.works, words.stringValue.hasSuffix("…") { words.stringValue.removeLast() }
        }
        words.isHidden = words.stringValue.isEmpty
        let extra = answer.map { [$0.agent ? "" : $0.text, now.more] } ?? [now.more]
        more.stringValue = extra.filter { !$0.isEmpty }.joined(separator: "\n")
        more.isHidden = more.stringValue.isEmpty
        sign.isHidden = signed?.sign == nil
        if let mark = signed?.sign {
            sign.image = NSImage(systemSymbolName: mark.name, accessibilityDescription: nil)
            sign.contentTintColor = mark.color
        }
        dots.isHidden = !now.style.works
        meter.isHidden = now.style != .listening || !words.isHidden
        keys.isHidden = !ask
        ignoresMouseEvents = !ask
        yes.write(now.yes == nil ? "Say “yes”" : "Yes", now.yes)
        no.write("No", "esc")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.backgroundColor = now.style.dot?.cgColor
        dot.isHidden = now.style.dot == nil
        CATransaction.commit()
        if now.style != .listening { tip(0); meter.reset() }
        place()
    }

    static func styled(_ markdown: Markdown, color: NSColor) -> NSAttributedString {
        let text = NSMutableAttributedString()
        var paragraph = NSMutableParagraphStyle()
        for run in markdown.runs {
            let weight: NSFont.Weight = run.style.contains(.stronglyEmphasized) ? .bold : .regular
            var font: NSFont = run.style.contains(.code) ? .monospacedSystemFont(ofSize: 15, weight: weight)
                : .systemFont(ofSize: 15, weight: weight)
            if run.style.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            if run.marker {
                paragraph = NSMutableParagraphStyle()
                paragraph.headIndent = min(Talk.textWidth / 2, (run.text as NSString).size(withAttributes: [.font: font]).width)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            if run.style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            text.append(NSAttributedString(string: run.text, attributes: attributes))
            if run.text == "\n" { paragraph = NSMutableParagraphStyle() }
        }
        return text
    }

    private func fitting(in area: CGRect) -> NSSize {
        let height = Talk.tallest(in: area), layout = NSLayoutManager()
        for label in [words, more] {
            let value = label.attributedStringValue
            var line = layout.defaultLineHeight(for: label.font ?? .systemFont(ofSize: 15))
            value.enumerateAttribute(.font, in: NSRange(location: 0, length: value.length)) { font, _, _ in
                if let font = font as? NSFont { line = max(line, layout.defaultLineHeight(for: font)) }
            }
            label.maximumNumberOfLines = max(3, Int((height - 90) / line))
        }
        whole.layoutSubtreeIfNeeded()
        // Fallback fonts and a second label can take more room than the line estimate.
        while said != nil, now.style != .ask, whole.fittingSize.height > height, words.maximumNumberOfLines > 1 {
            words.maximumNumberOfLines -= 1
            whole.layoutSubtreeIfNeeded()
        }
        return whole.fittingSize
    }

    private func place() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let place = Talk.place(fitting(in: area), in: area)
        if !isVisible || alphaValue < 1 {
            if !isVisible { alphaValue = 0 }
            setFrame(place.offsetBy(dx: 0, dy: 12), display: true)
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                animator().alphaValue = 1
                animator().setFrame(place, display: true)
            }
        } else {
            setFrame(place, display: true)
            orderFrontRegardless()
        }
        invalidateShadow()
        // With where it slides in from.
        placed(place.union(place.offsetBy(dx: 0, dy: 12)))
    }

    /// How loud the microphone is now, from 0 to 1.
    func level(_ value: Float) {
        meter.add(CGFloat(value))
        // Up with the voice at once, down more gently.
        tip(max(CGFloat(value), lift * 0.85))
    }

    private func tip(_ amount: CGFloat) {
        lift = amount
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        hat.transform = CATransform3DRotate(CATransform3DMakeTranslation(0, amount * 5, 0), amount * 0.2, 0, 0, 1)
        CATransaction.commit()
    }

    private static func picture(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    func hide() {
        guard isVisible else { return }
        showing += 1
        ignoresMouseEvents = true
        let current = showing
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Something shown meanwhile stays.
                guard let self, self.showing == current else { return }
                self.said = nil
                self.orderOut(nil)
            }
        }
    }
}

/// The bubble: round corners but the one at the icon, and a surface that lets little of what is behind it through.
private final class Balloon: NSView {
    private let back = NSVisualEffectView()
    private let tint = CAShapeLayer(), edge = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        back.material = .popover
        back.blendingMode = .behindWindow
        back.state = .active
        let image = NSImage(size: NSSize(width: 44, height: 44), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: Self.outline(rect)).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 21, left: 21, bottom: 21, right: 21)
        image.resizingMode = .stretch
        back.maskImage = image
        hold(back)
        edge.fillColor = nil
        edge.lineWidth = 0.5
        tint.zPosition = 1
        edge.zPosition = 3
        layer?.addSublayer(tint)
        layer?.addSublayer(edge)
    }

    required init?(coder: NSCoder) { nil }

    func hold(_ view: NSView, in room: NSEdgeInsets = NSEdgeInsetsZero) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: room.left),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -room.right),
            view.topAnchor.constraint(equalTo: topAnchor, constant: room.top),
            view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -room.bottom),
        ])
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.path = Self.outline(bounds.insetBy(dx: 0.25, dy: 0.25))
        tint.path = edge.path
        CATransaction.commit()
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        edge.strokeColor = NSColor.separatorColor.cgColor
        tint.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.6).cgColor
    }

    private static func outline(_ rect: CGRect) -> CGPath {
        let path = CGMutablePath(), round: CGFloat = 18, tight: CGFloat = 5
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY), radius: tight)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY), radius: round)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: round)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.midY), radius: round)
        path.closeSubpath()
        return path
    }
}

/// A button for an answer, with the key that gives it too. It takes only clicks of a real mouse or trackpad: one that a
/// program sent, such as the agent's own tool, is no answer of the user's.
private final class Key: NSView {
    var pressed: () -> Void = {}
    private let label = NSTextField(labelWithString: "")
    private let filled: Bool
    private var down = false, over = false

    init(filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4), label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func write(_ answer: String, _ key: String?) {
        let color: NSColor = filled ? .windowBackgroundColor : .labelColor
        let text = NSMutableAttributedString(string: answer, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                                                                          .foregroundColor: color])
        if let key {
            text.append(NSAttributedString(string: "  " + key, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                                            .foregroundColor: filled ? color : NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (filled ? NSColor.labelColor : NSColor.quaternaryLabelColor).cgColor
        layer?.opacity = down ? 0.6 : over ? 0.85 : 1
    }

    private static func real(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0
    }

    // The panel is never key, so every click is a first one.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { down = Key.real(event); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let answers = down && Key.real(event) && bounds.contains(convert(event.locationInWindow, from: nil))
        down = false
        needsDisplay = true
        if answers { pressed() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { over = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { over = false; needsDisplay = true }
    override func viewDidHide() { super.viewDidHide(); (down, over) = (false, false); needsDisplay = true }
}

/// Three dots that breathe while something runs.
private final class Dots: NSView {
    private let dots = (0 ..< 3).map { _ in CALayer() }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for (number, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(number) * 8, y: 0, width: 5, height: 5)
            dot.cornerRadius = 2.5
            dot.opacity = 0.35
            layer?.addSublayer(dot)
        }
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 21, height: 5) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { dots.forEach { $0.backgroundColor = NSColor.labelColor.cgColor } }

    // Animations of a window that was away are gone when it comes back.
    override func viewDidUnhide() { super.viewDidUnhide(); breathe() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); breathe() }

    private func breathe() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for (number, dot) in dots.enumerated() {
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.25
            breath.toValue = 0.9
            breath.duration = 0.5
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.isRemovedOnCompletion = false
            breath.beginTime = CACurrentMediaTime() + Double(number) * 0.18
            breath.fillMode = .backwards
            dot.add(breath, forKey: "breath")
        }
    }
}

/// A few bars that follow the voice: the newest in the middle, older ones spreading out.
private final class Meter: NSView {
    private static let bars = 7
    private var heard = [CGFloat](repeating: 0, count: (bars + 1) / 2)

    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Self.bars) * 6 - 3, height: 18) }

    func add(_ value: CGFloat) {
        // Falls more slowly than it rises, so a word stays visible.
        heard = [max(value, heard[0] * 0.7)] + heard.dropLast()
        needsDisplay = true
    }

    func reset() {
        heard = heard.map { _ in 0 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        let middle = Self.bars / 2
        for bar in 0 ..< Self.bars {
            let height = max(3, heard[abs(bar - middle)] * bounds.height)
            let rect = NSRect(x: CGFloat(bar) * 6, y: (bounds.height - height) / 2, width: 3, height: height)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
