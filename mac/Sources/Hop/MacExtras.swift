import AppKit
import MediaPlayer

/// Locks the Mac's screen, as Control-Command-Q does.
enum MacLock {
    static func lockNow() {
        // The same call the Lock Screen menu item uses (a private but long-standing system function)
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias LockFn = @convention(c) () -> Int32
            _ = unsafeBitCast(sym, to: LockFn.self)()
            return
        }
        // Fallback: sleep the display, which locks when "Require password immediately" is set
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}

/// "Find My Mac", started from the phone: a loud, looping sound at full volume until stopped (or 30 seconds).
/// The Stop window isn't modal, so Hop keeps working (and hearing from the phone) while it rings.
@MainActor
final class MacRinger: NSObject {
    private var sound: NSSound?
    private var oldVolume: Int?
    private var window: NSWindow?
    private var stopTask: Task<Void, Never>?

    func ring() {
        guard sound == nil else { return }
        oldVolume = Self.volume()
        Self.run("set volume without output muted")
        Self.run("set volume output volume 100")
        let s = NSSound(named: "Sosumi") ?? NSSound(named: "Glass")
        s?.loops = true
        s?.play()
        sound = s
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { self?.stop() }
        }
        let a = NSAlert()
        a.messageText = "Your phone is looking for this Mac"
        a.informativeText = "Hop is playing a sound so you can find it."
        let button = a.addButton(withTitle: "Stop")
        button.target = self
        button.action = #selector(stopClicked)
        a.layout()
        let w = a.window
        w.level = .floating
        w.center()
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func stopClicked() { stop() }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        sound?.stop()
        sound = nil
        if let v = oldVolume { Self.run("set volume output volume \(v)") }
        oldVolume = nil
        window?.orderOut(nil)
        window = nil
    }

    /// The current output volume (0-100), or nil if it couldn't be read (then it isn't restored either).
    private static func volume() -> Int? {
        var error: NSDictionary?
        guard let result = NSAppleScript(source: "output volume of (get volume settings)")?.executeAndReturnError(&error),
              error == nil else { return nil }
        return Int(result.int32Value)
    }

    private static func run(_ source: String) {
        var error: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
    }
}

/// Lets the Mac's play/pause and next/previous keys (and Control Center's Now Playing) control music on the phone.
/// Off by default, because while it's on, those keys go to the phone rather than to music playing on the Mac.
@MainActor
final class PhoneMediaKeys {
    var send: (String) -> Void = { _ in }
    private var registered = false
    private var targets: [Any] = []

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "mediaKeysControlPhone") }
        set { UserDefaults.standard.set(newValue, forKey: "mediaKeysControlPhone"); if !newValue { clear() } }
    }

    /// What the phone reported: shown in Now Playing while the keys are routed to the phone.
    func update(active: Bool, title: String, artist: String, app: String, playing: Bool) {
        guard enabled, active else { clear(); return }
        register()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title.isEmpty ? app : title,
            MPMediaItemPropertyArtist: artist.isEmpty ? "On your phone" : artist,
            MPMediaItemPropertyAlbumTitle: app,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        center.playbackState = playing ? .playing : .paused
    }

    private func register() {
        guard !registered else { return }
        registered = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ name: String) {
            command.isEnabled = true
            targets.append(command.addTarget { [weak self] _ in
                Task { @MainActor in self?.send(name) }
                return .success
            })
        }
        on(c.togglePlayPauseCommand, "toggle")
        on(c.playCommand, "play")
        on(c.pauseCommand, "pause")
        on(c.nextTrackCommand, "next")
        on(c.previousTrackCommand, "prev")
    }

    private func clear() {
        guard registered else { return }
        registered = false
        let c = MPRemoteCommandCenter.shared()
        for command in [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand, c.nextTrackCommand, c.previousTrackCommand] {
            command.removeTarget(nil)
        }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}

/// Write a new text message on the Mac; the phone sends it from its own number.
@MainActor
enum SMSCompose {
    /// Returns (to, text), or nil if cancelled.
    static func ask(phoneName: String) -> (String, String)? {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Send a text from \(phoneName)"
        a.informativeText = "It's sent by your phone, from your number. Standard SMS charges may apply."
        a.addButton(withTitle: "Send")
        a.addButton(withTitle: "Cancel")
        let to = NSTextField(frame: NSRect(x: 0, y: 92, width: 300, height: 24))
        to.placeholderString = "Phone number, e.g. +974 5555 1234"
        let body = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 84))
        body.isRichText = false
        body.font = .systemFont(ofSize: 13)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 84))
        scroll.documentView = body
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 118))
        box.addSubview(to)
        box.addSubview(scroll)
        a.accessoryView = box
        a.window.initialFirstResponder = to
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let number = to.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !number.isEmpty, !text.isEmpty else { return nil }
        return (number, text)
    }
}
