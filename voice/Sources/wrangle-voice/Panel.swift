import AppKit
import VoiceCore

/// The HUD: a glass card under the menu bar with a badge for what is happening, a title, and optionally a few
/// lines of detail and the keys that answer it. The app picks the badge, never the text, so words from the model
/// cannot pass for one of its questions.
final class Panel: NSPanel {
    enum Style {
        case listening, working, ask, done, failure, agent

        var symbol: String {
            switch self {
            case .listening: "waveform"
            case .working: "ellipsis"
            case .ask: "hand.raised.fill"
            case .done: "checkmark"
            case .failure: "exclamationmark"
            case .agent: "sparkles"
            }
        }

        var color: NSColor {
            switch self {
            case .listening: .systemPink
            case .working: .systemBlue
            case .ask: .systemOrange
            case .done: .systemGreen
            case .failure: .systemRed
            case .agent: .systemPurple
            }
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static let textWidth: CGFloat = 400
    private static let markSize: CGFloat = 46
    private static let badgeSize: CGFloat = 20

    private let mark = NSImageView()
    private let meter = Meter()
    private let hat = CALayer()
    private var lift: CGFloat = 0
    private let badge = NSView()
    private let icon = NSImageView()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let card = NSStackView()
    private let glass = NSGlassEffectView()
    private var style: Style?
    private var showing = 0
    /// Where the panel now is, each time it is shown: the agent's drawing gives way to it.
    var placed: (NSRect) -> Void = { _ in }
    /// Where it last came to rest: the bubble goes below it.
    private(set) var place = NSRect.zero

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        badge.wantsLayer = true
        badge.layer?.cornerRadius = Self.badgeSize / 2
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 10, weight: .bold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        mark.image = Self.picture("HudBase") ?? NSApp.applicationIconImage
        mark.imageScaling = .scaleProportionallyUpOrDown
        let emblem = NSView()
        emblem.wantsLayer = true
        // The hat is its own picture over the window, so it can move. It turns about its brim.
        if Self.picture("HudBase") != nil, let picture = Self.picture("HudHat") {
            hat.contents = picture
            hat.anchorPoint = CGPoint(x: 0.59, y: 0.63)
            hat.bounds = CGRect(x: 0, y: 0, width: Self.markSize, height: Self.markSize)
            hat.position = CGPoint(x: Self.markSize * 0.59, y: 4 + Self.markSize * 0.63)
            hat.zPosition = 1
            emblem.layer?.addSublayer(hat)
        }
        for view in [mark, badge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            emblem.addSubview(view)
        }

        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = .secondaryLabelColor
        for label in [heading, detail, hint] {
            label.preferredMaxLayoutWidth = Self.textWidth
            label.isSelectable = false
        }
        let text = NSStackView(views: [heading, detail, hint])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setCustomSpacing(8, after: detail)

        card.setViews([emblem, text, meter], in: .leading)
        card.orientation = .horizontal
        card.alignment = .centerY
        card.spacing = 14
        card.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 22)

        glass.contentView = card
        glass.cornerRadius = 24
        contentView = glass

        NSLayoutConstraint.activate([
            emblem.widthAnchor.constraint(equalToConstant: Self.markSize + 4),
            emblem.heightAnchor.constraint(equalToConstant: Self.markSize + 4),
            mark.widthAnchor.constraint(equalToConstant: Self.markSize),
            mark.heightAnchor.constraint(equalToConstant: Self.markSize),
            mark.leadingAnchor.constraint(equalTo: emblem.leadingAnchor),
            mark.topAnchor.constraint(equalTo: emblem.topAnchor),
            badge.trailingAnchor.constraint(equalTo: emblem.trailingAnchor),
            badge.bottomAnchor.constraint(equalTo: emblem.bottomAnchor),
            badge.widthAnchor.constraint(equalToConstant: Self.badgeSize),
            badge.heightAnchor.constraint(equalToConstant: Self.badgeSize),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            text.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: Self.textWidth),
        ])
    }

    func show(_ style: Style, _ words: String, detail body: String = "", hint keys: String = "") {
        showing += 1
        heading.stringValue = brief(words)
        detail.stringValue = brief(body)
        hint.stringValue = keys
        detail.isHidden = body.isEmpty
        hint.isHidden = keys.isEmpty
        badge.layer?.backgroundColor = style.color.cgColor
        meter.isHidden = style != .listening
        if style != .listening { tip(0) }
        if self.style != style {
            self.style = style
            icon.removeAllSymbolEffects()
            icon.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
            meter.reset()
            switch style {
            case .working: icon.addSymbolEffect(.variableColor.iterative, options: .repeating)
            case .agent: icon.addSymbolEffect(.pulse, options: .repeating)
            default: break
            }
        }

        card.layoutSubtreeIfNeeded()
        let size = card.fittingSize
        guard let area = NSScreen.main?.visibleFrame else { return }
        // Under the menu bar, clear of the middle of the screen, where macOS asks its own questions.
        let place = NSRect(x: (area.midX - size.width / 2).rounded(), y: area.maxY - size.height - 10,
                           width: size.width, height: size.height)
        self.place = place
        let appearing = !isVisible || alphaValue < 1
        if appearing {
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
        let current = showing
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Something shown meanwhile stays.
                guard let self, self.showing == current else { return }
                self.style = nil
                self.orderOut(nil)
            }
        }
    }
}

/// A few bars that follow the voice: the newest in the middle, older ones spreading out.
private final class Meter: NSView {
    private static let bars = 9
    private var heard = [CGFloat](repeating: 0, count: (bars + 1) / 2)

    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Self.bars) * 6 - 3, height: 30) }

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
        NSColor.systemPink.setFill()
        let middle = Self.bars / 2
        for bar in 0 ..< Self.bars {
            let height = max(3, heard[abs(bar - middle)] * bounds.height)
            let rect = NSRect(x: CGFloat(bar) * 6, y: (bounds.height - height) / 2, width: 3, height: height)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
