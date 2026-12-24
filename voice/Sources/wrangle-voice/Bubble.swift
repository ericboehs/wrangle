import AppKit
import VoiceCore

/// A glass card just below the HUD with what the agent said, or what came of a request. It has no badge, no meter
/// and no key hints, and an agent's words have a violet bar and a title of their own, so nothing in it looks like
/// one of the HUD's questions. Like the HUD it is click-through, never key and never in the agent's pictures (they
/// hold only the app in front and the menu bar); the app takes it away before anything clicks.
final class Bubble: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static let textWidth: CGFloat = 460
    private let bar = NSView()
    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let card = NSStackView()
    private let glass = NSGlassEffectView()
    private var showing = 0
    private var up = false
    private var hud = NSRect.zero
    /// Where it now is, each time it is shown or moves: the agent's drawing gives way to it.
    var placed: (NSRect) -> Void = { _ in }
    /// Its place while it is up, for the drawing to keep out of.
    var place: NSRect? { up ? frame : nil }

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        bar.wantsLayer = true
        bar.layer?.cornerRadius = 1.5
        icon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        body.font = .systemFont(ofSize: 14)
        body.isSelectable = false
        body.preferredMaxLayoutWidth = Self.textWidth
        body.cell?.truncatesLastVisibleLine = true

        let title = NSStackView(views: [icon, heading])
        title.spacing = 5
        let text = NSStackView(views: [title, body])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 5
        card.setViews([bar, text], in: .leading)
        card.orientation = .horizontal
        card.alignment = .centerY
        card.spacing = 11
        card.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 13, right: 18)
        glass.contentView = card
        glass.cornerRadius = 20
        contentView = glass
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 3),
            bar.heightAnchor.constraint(equalTo: text.heightAnchor),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: Self.textWidth),
        ])
    }

    /// Replaces what it showed.
    func show(_ said: Said, below hud: NSRect) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        showing += 1
        self.hud = hud
        let color: NSColor = said.failed ? .systemRed : said.agent ? .systemPurple : .systemGreen
        heading.stringValue = said.title
        heading.textColor = said.agent ? .systemPurple : .labelColor
        icon.image = NSImage(systemSymbolName: said.agent ? "sparkles" : said.failed ? "exclamationmark" : "checkmark",
                             accessibilityDescription: nil)
        icon.contentTintColor = color
        bar.isHidden = !said.agent
        bar.layer?.backgroundColor = NSColor.systemPurple.cgColor
        glass.tintColor = said.agent ? NSColor.systemPurple.withAlphaComponent(0.12) : nil
        body.stringValue = said.text
        body.isHidden = said.text.isEmpty
        let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 14))
        body.maximumNumberOfLines = max(3, Int((Said.tallest(below: hud, in: area) - 60) / line))
        card.layoutSubtreeIfNeeded()
        setFrame(Said.place(card.fittingSize, below: hud, in: area), display: true)
        // Takes the place of a fade still under way from `hide`, which would go on to nothing.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
        up = true
        orderFrontRegardless()
        invalidateShadow()
        placed(frame)
    }

    /// The HUD moved or grew: stay just below it.
    func follow(_ hud: NSRect) {
        guard up, hud != self.hud, let area = NSScreen.main?.visibleFrame else { return }
        self.hud = hud
        setFrame(Said.place(frame.size, below: hud, in: area), display: true)
        placed(frame)
    }

    /// `now`: something is about to click, or a question goes up; nothing may be left in the way.
    func hide(now: Bool = false) {
        guard isVisible, up || now else { return }
        up = false
        showing += 1
        if now { orderOut(nil); return }
        let current = showing
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Something shown meanwhile stays.
                guard let self, self.showing == current else { return }
                self.orderOut(nil)
            }
        }
    }
}
