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
    private static let badgeSize: CGFloat = 38

    private let badge = NSView()
    private let icon = NSImageView()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let card = NSStackView()
    private let glass = NSGlassEffectView()
    private var style: Style?
    private var showing = 0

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
        icon.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)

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

        card.setViews([badge, text], in: .leading)
        card.orientation = .horizontal
        card.alignment = .centerY
        card.spacing = 14
        card.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 22)

        glass.contentView = card
        glass.cornerRadius = 24
        contentView = glass

        NSLayoutConstraint.activate([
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
        if self.style != style {
            self.style = style
            icon.removeAllSymbolEffects()
            icon.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
            switch style {
            case .listening, .working: icon.addSymbolEffect(.variableColor.iterative, options: .repeating)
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
