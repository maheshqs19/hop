import AppKit

/// Universal clipboard: text copied on the Mac appears on the phone's clipboard and the other way round.
///
/// Mac → phone goes over the Hop link (or the debugging connection). Android doesn't let apps read the
/// clipboard in the background, so phone → Mac comes through a quiet scrcpy connection with no picture or
/// sound, which reports the phone's clipboard as it changes. Passwords (copies marked concealed or transient,
/// as password managers and Hop's own codes do) are never synced.
@MainActor
final class ClipboardSync {
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "clipboardSync") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clipboardSync"); newValue ? start() : stop() }
    }
    /** Sends text to the phone over the Hop link; returns false when it isn't connected. */
    var sendOverLink: (String) -> Bool = { _ in false }
    /** Sends an image file to the phone's clipboard over the Hop link; returns false when it isn't connected. */
    var sendImageOverLink: (URL) -> Bool = { _ in false }
    /** Where the phone is on Wi-Fi (only while the Hop link vouches for it), for the background connection. */
    var phoneIP: () -> String? = { nil }
    /** The phone put something on the Mac's clipboard (shown, so it never happens unnoticed). */
    var onPhoneCopied: (String) -> Void = { _ in }

    private var timer: Timer?
    private var changeCount = NSPasteboard.general.changeCount
    private var lastSynced = ""
    private var stream: PhoneStream?
    private var connecting = false
    private var lastAttempt = Date.distantPast

    func start() {
        guard enabled, timer == nil else { return }
        changeCount = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.2
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        stream?.stop()
        stream = nil
    }

    private func tick() {
        let pb = NSPasteboard.general
        if pb.changeCount != changeCount {
            changeCount = pb.changeCount
            macCopied(pb)
        }
        // Keep the listening connection up while the phone is reachable; retry every half minute
        if stream == nil, !connecting, Date().timeIntervalSince(lastAttempt) > 30 { connect() }
    }

    private func macCopied(_ pb: NSPasteboard) {
        let types = pb.types ?? []
        if types.contains(.init("org.nspasteboard.ConcealedType")) || types.contains(.init("org.nspasteboard.TransientType")) { return }
        // An image (a screenshot copied with ⌃⇧⌘4, or Copy Image in a browser) goes to the phone's clipboard too.
        // Only over the encrypted Hop link: the debugging connection's clipboard carries text only
        if pb.string(forType: .string) == nil, types.contains(.png) || types.contains(.tiff) {
            macCopiedImage(pb)
            return
        }
        guard let text = pb.string(forType: .string), !text.isEmpty, text != lastSynced, text.utf8.count < 100_000 else { return }
        lastSynced = text
        // The encrypted Hop link first; the debugging connection (not encrypted over Wi-Fi) only when it's down
        if !sendOverLink(text) { stream?.setClipboard(text, paste: false) }
    }

    private func macCopiedImage(_ pb: NSPasteboard) {
        let png: Data? = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap {
            NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
        }
        guard let png, png.count < 20 << 20 else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Hop-clip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Earlier copies have long been sent; a fresh name each time so a file is never rewritten mid-transfer
        let old = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in old where (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map({ Date().timeIntervalSince($0) > 300 }) ?? true { try? FileManager.default.removeItem(at: f) }
        let url = dir.appendingPathComponent("clip-\(UUID().uuidString.prefix(8)).png")
        guard (try? png.write(to: url)) != nil else { return }
        lastSynced = ""
        _ = sendImageOverLink(url)
    }

    /// An image the phone sent for the clipboard (copied there, then the Quick Settings tile tapped).
    func phoneCopiedImage(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
        changeCount = pb.changeCount // our own change: don't send it back
    }

    /// Text copied on the phone, delivered by the Hop helper over the encrypted link (no debugging connection needed).
    func phoneClipboardText(_ text: String) {
        guard enabled, !text.isEmpty, text.utf8.count < 100_000 else { return }
        phoneCopied(text)
    }

    private func phoneCopied(_ text: String) {
        guard text != lastSynced else { return }
        lastSynced = text
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        // Clipboard managers and Apple's Universal Clipboard shouldn't keep it: it may be a password copied on the phone
        pb.setString("", forType: .init("org.nspasteboard.TransientType"))
        changeCount = pb.changeCount // our own change: don't send it back
        onPhoneCopied(text)
    }

    private func connect() {
        connecting = true
        lastAttempt = Date()
        Task {
            defer { connecting = false }
            guard let s = try? await Mirror.openStream(phoneIP: phoneIP(), controlOnly: true) else { return }
            s.onClipboard = { [weak self] text in self?.phoneCopied(text) }
            s.onEnded = { [weak self, weak s] _ in
                guard let self, self.stream === s else { return }
                self.stream = nil
            }
            stream = s
            s.start()
        }
    }
}
