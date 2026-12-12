import AppKit

/// Type on the phone with the Mac's keyboard, without opening the phone window: a small floating panel that
/// sends every key press to the phone over a quiet debugging connection (no picture). ⌘V pastes the Mac's
/// clipboard into the phone; close the panel (or press ⌘W) to stop.
@MainActor
final class KeyboardPanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var stream: PhoneStream?
    var isOpen: Bool { panel != nil }
    var onChange: () -> Void = {}
    var onFailed: () -> Void = {}

    func open(phoneIP: String?, phoneName: String) async {
        if let panel { panel.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        guard let s = try? await Mirror.openStream(phoneIP: phoneIP, controlOnly: true) else { onFailed(); return }
        s.onEnded = { [weak self] _ in self?.close() }
        s.start()
        stream = s

        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 92),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Typing on \(phoneName)"
        p.isFloatingPanel = true
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.delegate = self
        let view = KeyCatcherView(frame: p.contentRect(forFrameRect: p.frame))
        view.stream = s
        view.onClose = { [weak self] in self?.close() }
        p.contentView = view
        p.center()
        panel = p
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
        onChange()
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        p.delegate = nil
        p.close()
        stream?.stop()
        stream = nil
        onChange()
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { close() }
    }
}

/// Catches key presses and turns them into Android key events or typed text (the same mapping as the phone window).
@MainActor
private final class KeyCatcherView: NSView {
    weak var stream: PhoneStream?
    var onClose: () -> Void = {}
    private let label = NSTextField(wrappingLabelWithString:
        "Everything you type goes to your phone. ⌘V pastes your Mac's clipboard there.")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: 16, dy: 16)
    }

    override func keyDown(with event: NSEvent) {
        guard let stream else { return }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v": if let t = NSPasteboard.general.string(forType: .string) { stream.setClipboard(t, paste: true) }
            case "w": onClose()
            default: super.keyDown(with: event)
            }
            return
        }
        // Return, delete, forward delete, tab, escape and the arrows become Android keycodes; the rest is typed as text
        let special: [UInt16: UInt32] = [36: 66, 76: 66, 51: 67, 117: 112, 48: 61, 53: 111, 123: 21, 124: 22, 125: 20, 126: 19]
        if let code = special[event.keyCode] { stream.key(code); return }
        if let chars = event.characters, !chars.isEmpty, chars.unicodeScalars.allSatisfy({ $0.value >= 32 }) {
            stream.text(chars)
        }
    }
}
