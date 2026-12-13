import AppKit

/// Continuity Camera with the phone: take a photo, scan a document, draw a sketch or mark up an image, and the result
/// lands on the Mac. Use it from Hop's menu (the result goes on the clipboard) or from the right-click / app menu
/// Services in Notes, Pages, Mail, TextEdit and other apps, where it's inserted right at the cursor.
///
/// The phone's camera, scanner or drawing canvas opens by itself: Hop starts it over the debugging connection, or the
/// phone shows a one-tap notification when there isn't one. The phone only opens a capture the Mac announced over
/// the encrypted link moments before.
@MainActor
final class ContinuityCamera {
    enum Kind: String { case photo, scan, sketch, markup }

    /** Sends a message over the encrypted Hop link; false when it's down. */
    var send: ([String: Any]) -> Bool = { _ in false }
    /** Sends a file over the Hop link with extra announcement fields. */
    var sendFile: (URL, [String: Any]) -> Bool = { _, _ in false }
    var phoneIP: () -> String? = { nil }
    var hud: ConnectHUD?
    var phoneName: () -> String = { "your phone" }

    private var pending: [String: CheckedContinuation<URL?, Never>] = [:]
    var isBusy: Bool { !pending.isEmpty }

    /// Runs one capture and returns the file the phone sent back, or nil if it was cancelled or timed out.
    func capture(_ kind: Kind, image: URL? = nil) async -> URL? {
        guard pending.isEmpty else { return nil } // one at a time, like the system's own
        let req = String(UUID().uuidString.prefix(13)).lowercased()
        guard send(["t": "capture-req", "req": req, "kind": kind.rawValue]) else {
            hud?.show("Phone not connected", style: .info, hideAfter: 2)
            return nil
        }
        if kind == .markup {
            guard let image, sendFile(image, ["kind": "markup-src", "req": req]) else { return nil }
        }
        // Open the capture screen on the phone. The shell is allowed to start it; a notification does it otherwise.
        // A short pause first so the request (over the link) is there before the screen (over adb) opens; the phone
        // also waits a few seconds for it.
        try? await Task.sleep(for: .milliseconds(300))
        let out = await Mirror.phoneShell(phoneIP: phoneIP(), ["am", "start", "-n", "com.phonemod.hop/.CaptureActivity",
                                                               "--es", "req", req, "--es", "kind", kind.rawValue])
        if out == nil || out!.contains("Error") {
            _ = send(["t": "capture-notify", "req": req])
        }
        hud?.show(prompt(kind, opened: out != nil && !out!.contains("Error")), style: .working)

        let id = req
        let url: URL? = await withCheckedContinuation { c in
            pending[id] = c
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(180))
                self?.finish(id, nil)
            }
        }
        if url != nil { hud?.show(done(kind), style: .done, hideAfter: 1.2) } else { hud?.hide() }
        return url
    }

    /// The phone's result arrived (a file announced with kind "capture").
    func received(req: String, url: URL) { finish(req, url) }

    /// Cancelled on the phone, or the user gave up.
    func cancelled(req: String) { finish(req, nil) }

    func cancelAll() { for id in Array(pending.keys) { finish(id, nil) } }

    private func finish(_ req: String, _ url: URL?) {
        pending.removeValue(forKey: req)?.resume(returning: url)
    }

    private func prompt(_ kind: Kind, opened: Bool) -> String {
        let phone = phoneName()
        switch kind {
        case .photo: return opened ? "Take the photo on \(phone)" : "Tap the notification on \(phone) to take the photo"
        case .scan: return opened ? "Scan on \(phone)" : "Tap the notification on \(phone) to scan"
        case .sketch: return opened ? "Draw on \(phone), then Send to Mac" : "Tap the notification on \(phone) to draw"
        case .markup: return opened ? "Mark up on \(phone), then Send to Mac" : "Tap the notification on \(phone) to mark up"
        }
    }

    private func done(_ kind: Kind) -> String {
        switch kind {
        case .photo: return "Photo added"
        case .scan: return "Scan added"
        case .sketch: return "Sketch added"
        case .markup: return "Markup added"
        }
    }

    // MARK: pasteboard

    /// Puts a capture on a pasteboard as the richest types apps understand: a PDF for multi-page scans (plus the first
    /// page as an image), otherwise the image itself.
    static func write(_ url: URL, to pb: NSPasteboard) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        pb.clearContents()
        if url.pathExtension.lowercased() == "pdf" {
            pb.setData(data, forType: .pdf)
            if let rep = NSPDFImageRep(data: data) {
                let image = NSImage(size: rep.size)
                image.addRepresentation(rep)
                if let tiff = image.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
            }
            return true
        }
        guard let image = NSImage(data: data) else { return false }
        return pb.writeObjects([image])
    }
}

/// The Services that put Continuity Camera into other apps' menus (declared in Info.plist under NSServices).
/// A service has to answer while the asking app waits, so the reply is gathered here while Hop keeps running.
@MainActor
final class ServiceProvider: NSObject {
    let camera: ContinuityCamera

    init(camera: ContinuityCamera) { self.camera = camera }

    @objc func takePhoto(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        run(.photo, pboard, error)
    }

    @objc func scanDocument(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        run(.scan, pboard, error)
    }

    @objc func addSketch(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        run(.sketch, pboard, error)
    }

    /// Mark up the selected image on the phone; the marked-up version replaces it.
    @objc func markUpImage(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let image = NSImage(pasteboard: pboard), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            error.pointee = "Select an image to mark up."
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hop-markup-\(UUID().uuidString.prefix(8)).png")
        guard (try? png.write(to: url)) != nil else { return }
        run(.markup, pboard, error, image: url)
        try? FileManager.default.removeItem(at: url)
    }

    private final class Box { var url: URL?; var done = false }

    private func run(_ kind: ContinuityCamera.Kind, _ pboard: NSPasteboard, _ error: AutoreleasingUnsafeMutablePointer<NSString?>,
                     image: URL? = nil) {
        let box = Box()
        Task { @MainActor in
            box.url = await camera.capture(kind, image: image)
            box.done = true
        }
        // Keep Hop running (the link, the banner) while the phone works; the asking app waits for the answer
        let deadline = Date().addingTimeInterval(190)
        while !box.done && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        guard let url = box.url else {
            error.pointee = "Nothing came back from the phone."
            return
        }
        if !ContinuityCamera.write(url, to: pboard) { error.pointee = "The phone's picture couldn't be read." }
        try? FileManager.default.removeItem(at: url)
    }
}
