import AppKit

/// Hop's on-screen messages, styled and placed like macOS notification banners: a frosted card at the top-right
/// of the screen you're using, just below the menu bar. It says what the phone connection is doing (connecting,
/// connected, moved away, what went wrong), shows the phone's notifications (with reply) and incoming calls
/// (answer or decline). It slides in from the right; swipe it away with two fingers, or click a status message.
/// It follows Light and Dark mode, and stays out of screen sharing and recordings.
@MainActor
final class ConnectHUD {
    enum Style { case working, done, info }
    private enum Mode: Equatable { case status, notification(String), call }

    /// Banner size and placement, close to the system's own notification banners.
    static let bannerWidth: CGFloat = 360
    private static let margin: CGFloat = 12
    private static let topGap: CGFloat = 10

    private var panel: BannerPanel?
    private let banner = BannerView()
    private var hideTask: Task<Void, Never>?
    private var mode = Mode.status
    private var hovering = false

    init() {
        banner.onSwipeAway = { [weak self] in self?.dismissByUser() }
        banner.onClickStatus = { [weak self] in self?.hide() }
    }

    func show(_ text: String, style: Style, hideAfter: TimeInterval? = nil) {
        // A ringing call keeps its banner until it's answered, declined or over
        if mode == .call, panel?.isVisible == true { return }
        mode = .status
        banner.set(text: text, style: style)
        present(width: banner.preferredWidth, interactive: false, hideAfter: hideAfter)
    }

    /// A phone notification, with Reply when the app allows it. Stays while hovered or replying.
    func showNotification(id: String, app: String, title: String, text: String, icon: NSImage?, canReply: Bool,
                          onReply: @escaping (String) -> Void, onDismiss: @escaping () -> Void, onOpen: @escaping () -> Void) {
        if mode == .call, panel?.isVisible == true { return }
        mode = .notification(id)
        let card = NotificationCard(app: app, title: title, text: text, icon: icon, canReply: canReply)
        card.onReply = { [weak self] reply in
            onReply(reply)
            self?.mode = .status
            self?.show("Reply sent", style: .done, hideAfter: 1.2)
        }
        card.onDismiss = { [weak self] in onDismiss(); self?.hide() }
        card.onClose = { [weak self] in self?.hide() }
        card.onOpen = { [weak self] in onOpen(); self?.hide() }
        card.onHover = { [weak self] inside in
            guard let self else { return }
            hovering = inside
            if inside { hideTask?.cancel() } else if !card.replying { scheduleHide(after: 3) }
        }
        card.onReplying = { [weak self] in self?.hideTask?.cancel(); self?.panel?.makeKey() }
        banner.setCard(card, height: NotificationCard.height, theme: .normal)
        present(width: Self.bannerWidth, interactive: true, hideAfter: 6)
    }

    /// Takes the notification away if it's still showing (it was opened or dismissed on the phone).
    func removeNotification(id: String) {
        if mode == .notification(id), panel?.isVisible == true { hide() }
    }

    func showCall(name: String, detail: String, onAnswer: @escaping () -> Void, onDecline: @escaping () -> Void) {
        mode = .call
        let card = CallCard(name: name, detail: detail)
        card.onAnswer = { [weak self] in onAnswer(); self?.callEnded("Answered on your phone") }
        card.onDecline = { [weak self] in onDecline(); self?.callEnded("Declined") }
        banner.setCard(card, height: CallCard.height, theme: .call)
        present(width: Self.bannerWidth, interactive: true, hideAfter: nil)
    }

    func callEnded(_ text: String? = nil) {
        guard mode == .call else { return }
        mode = .status
        if let text { show(text, style: .info, hideAfter: 1.5) } else { hide() }
    }

    /// Swiped away: a ringing call stays on the phone, so just tidy the banner away.
    private func dismissByUser() {
        if mode == .call { mode = .status }
        hide()
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.hovering else { return }
            self.hide()
        }
    }

    private func present(width: CGFloat, interactive: Bool, hideAfter: TimeInterval?) {
        hideTask?.cancel()
        let panel = self.panel ?? makePanel()
        panel.interactive = interactive
        panel.ignoresMouseEvents = false // status banners can be clicked or swiped away too
        let target = Self.frame(width: width, height: banner.contentHeight)
        if !panel.isVisible {
            // Slides in from the right edge, like a system banner
            panel.setFrame(target.offsetBy(dx: target.width * 0.35 + Self.margin, dy: 0), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.38
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            // Already showing: change to the new content's size in place
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            }
        }
        panel.invalidateShadow()
        if let hideAfter { scheduleHide(after: hideAfter) }
    }

    func hide() {
        hideTask?.cancel()
        hovering = false
        if mode != .call { mode = .status }
        guard let panel, panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        let out = panel.frame.offsetBy(dx: panel.frame.width * 0.35 + Self.margin, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.6)
            panel.animator().setFrame(out, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in panel?.orderOut(nil) }
        })
    }

    /// Where the phone window grows out of and shrinks back into: the banner corner, top-right.
    static var anchor: CGPoint {
        let v = screen.visibleFrame
        return CGPoint(x: v.maxX - margin - bannerWidth / 2, y: v.maxY - topGap - 30)
    }

    // MARK: geometry

    /// The screen you're working on (the one with the active window and menu bar).
    private static var screen: NSScreen { NSScreen.main ?? NSScreen.screens[0] }

    /// Top-right of the screen, just below the menu bar, where macOS shows its own banners.
    private static func frame(width: CGFloat, height: CGFloat) -> NSRect {
        let v = screen.visibleFrame
        return NSRect(x: v.maxX - width - margin, y: v.maxY - height - topGap, width: width, height: height)
    }

    private func makePanel() -> BannerPanel {
        let p = BannerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar // above ordinary windows, like system banners
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        p.sharingType = .none // notifications, codes and callers stay out of screen shares and recordings
        p.contentView = banner
        panel = p
        return p
    }
}

/// Can take keyboard focus (for typing a reply) without bringing Hop to the front.
@MainActor
private final class BannerPanel: NSPanel {
    var interactive = false
    override var canBecomeKey: Bool { interactive }
}

/// The banner itself: a frosted, rounded card holding either a status line (icon, message, spinner or tick)
/// or a richer card (a notification or a call).
@MainActor
private final class BannerView: NSView {
    enum Theme { case normal, call }
    static let cornerRadius: CGFloat = 16
    /** Height of the current content. */
    private(set) var contentHeight: CGFloat = 52
    var onSwipeAway: () -> Void = {}
    var onClickStatus: () -> Void = {}

    private let background = NSVisualEffectView()
    private var card: NSView?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let spinner = Spinner()
    private let tick = NSImageView()
    private var theme = Theme.normal
    /** The message's natural width, measured once per message. */
    private var textWidth: CGFloat = 0
    private var swipe: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = Self.cornerRadius
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.5
        addSubview(background)
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        tick.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        tick.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        tick.contentTintColor = .systemGreen
        [icon, label, spinner, tick].forEach(background.addSubview)
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    /// A hairline edge like the system's banners; green while a call is ringing.
    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = theme == .call ? .systemGreen.withAlphaComponent(0.7) : .separatorColor
            background.layer?.borderColor = color.cgColor
        }
    }

    /// Replaces the status line with a richer card (a notification or a call).
    func setCard(_ view: NSView, height: CGFloat, theme: Theme) {
        card?.removeFromSuperview()
        card = view
        contentHeight = height
        self.theme = theme
        background.addSubview(view)
        [icon, label, spinner, tick].forEach { $0.isHidden = true }
        icon.layer?.removeAnimation(forKey: "breathe")
        updateBorder()
        needsLayout = true
    }

    func set(text: String, style: ConnectHUD.Style) {
        card?.removeFromSuperview()
        card = nil
        contentHeight = 52
        theme = .normal
        updateBorder()
        [icon, label].forEach { $0.isHidden = false }
        label.stringValue = text
        textWidth = ceil((text as NSString).size(withAttributes: [.font: label.font!]).width) + 4
        icon.layer?.removeAnimation(forKey: "breathe")
        if style == .working {
            // The app icon breathes gently while something's in progress
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.55
            breathe.duration = 0.8
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            icon.wantsLayer = true
            icon.layer?.add(breathe, forKey: "breathe")
        }
        spinner.isHidden = style != .working
        tick.isHidden = style != .done
        needsLayout = true
    }

    /// Fits the message, between a compact pill and a full banner.
    var preferredWidth: CGFloat {
        let accessory: CGFloat = spinner.isHidden && tick.isHidden ? 0 : 28
        return min(ConnectHUD.bannerWidth, max(200, 14 + 28 + 10 + textWidth + accessory + 16))
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        card?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        let h = bounds.height
        let hasAccessory = !(spinner.isHidden && tick.isHidden)
        let x: CGFloat = 14
        icon.frame = NSRect(x: x, y: (h - 28) / 2, width: 28, height: 28)
        let labelX = x + 28 + 10
        let right: CGFloat = hasAccessory ? 16 + 18 + 10 : 16
        label.frame = NSRect(x: labelX, y: (h - 18) / 2, width: max(0, bounds.width - labelX - right), height: 18)
        spinner.frame = NSRect(x: bounds.width - 16 - 16, y: (h - 16) / 2, width: 16, height: 16)
        tick.frame = NSRect(x: bounds.width - 16 - 18, y: (h - 18) / 2, width: 18, height: 18)
    }

    // MARK: dismissing

    /// A two-finger swipe to the right sends the banner away, as with system notifications.
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { super.scrollWheel(with: event); return }
        if event.phase == .began { swipe = 0 }
        // How far the fingers moved to the right, whichever way "natural scrolling" is set
        swipe += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        if swipe > 40 {
            swipe = 0
            onSwipeAway()
        }
        if event.phase == .ended || event.phase == .cancelled { swipe = 0 }
    }

    /// A status message is one piece: clicks and swipes anywhere on it come here. A notification or call card
    /// keeps its own buttons, reply field and click-to-open.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard card == nil else { return super.hitTest(point) }
        return frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    /// Clicking a status message (not a notification or call card) puts it away.
    override func mouseUp(with event: NSEvent) {
        if card == nil { onClickStatus() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A small spinning arc in the label colour (adapts to Light and Dark mode).
@MainActor
private final class Spinner: NSView {
    private let arc = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.strokeEnd = 0.75
        layer?.addSublayer(arc)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
        updateColor()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { arc.strokeColor = NSColor.secondaryLabelColor.cgColor }
    }

    override func layout() {
        super.layout()
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 2, dy: 2), transform: nil)
    }
}
