import AppKit

/// The phone's camera in a window on the Mac (Android 12+), with Take Photo (Space) and Switch Camera.
/// Useful as a document camera, or captured by OBS or screen sharing. It isn't a system camera for Zoom or FaceTime:
/// that needs a macOS camera extension, which needs a paid Apple developer account to sign.
@MainActor
final class PhoneCamera {
    private var window: PhoneWindow?
    private var decoder: FrameDecoder?
    private(set) var front = false
    private var switching = false
    /** Clockwise turn the picture needs to stand upright, as the phone last reported it (for saved photos too). */
    private var rotation = 0
    var isRunning: Bool { window != nil }
    var onChange: () -> Void = {}
    /** The window is up with a live picture. */
    var onShown: () -> Void = {}
    /** A photo was saved (or nil if there was no picture yet). */
    var onPhoto: (URL?) -> Void = { _ in }
    /** It couldn't start (e.g. no cable or wireless debugging, or Android older than 12). */
    var onFailed: () -> Void = {}
    /** Sends a message to the phone over Hop's link (asks it to report how it's held while the window is open). */
    var send: ([String: Any]) -> Void = { _ in }

    func start(phoneIP: String?, title: String, front: Bool = false) async throws {
        window?.close()
        self.front = front
        rotation = 0
        let stream = try await Mirror.openStream(phoneIP: phoneIP, camera: front ? "front" : "back")
        let d = FrameDecoder()
        stream.decoder = d
        decoder = d
        let w = PhoneWindow(stream: stream, title: title, camera: true)
        w.onTakePhoto = { [weak self] in self?.takePhoto() }
        w.onSwitchCamera = { [weak self] in
            guard let self else { return }
            Task { await self.switchCamera(phoneIP: phoneIP) }
        }
        w.onClose = { [weak self, weak w] in
            guard let self, self.window === w else { return }
            if w?.presented == false { self.onFailed() }
            self.window = nil
            self.decoder = nil
            self.send(["t": "cam-orient", "on": false])
            self.onChange()
        }
        w.onShown = { [weak self] in self?.onShown(); self?.onChange() }
        closeWhenEnded(stream, w)
        stream.start()
        window = w
        send(["t": "cam-orient", "on": true, "facing": front ? "front" : "back"])
        onChange()
        // The window stays hidden until the first picture; give up if none comes
        Task { [weak self, weak w] in
            try? await Task.sleep(for: .seconds(15))
            if let w, w.presented == false, self?.window === w { w.close() }
        }
    }

    /// Switches between the back and front cameras in the same window: the last picture stays up, blurred, while
    /// the other camera connects (scrcpy can't change cameras within one connection).
    func switchCamera(phoneIP: String?) async {
        guard let w = window, !switching else { return }
        switching = true
        defer { switching = false }
        let wanted = !front
        w.beginCameraSwitch() // also lets go of the camera, so the other one can open
        // The other camera, or back to this one if that fails
        for facing in [wanted, !wanted] {
            guard let s = try? await Mirror.openStream(phoneIP: phoneIP, camera: facing ? "front" : "back") else { continue }
            guard window === w else { s.stop(); return } // closed meanwhile
            s.decoder = decoder
            front = facing
            closeWhenEnded(s, w)
            w.attachCameraStream(s)
            s.start()
            send(["t": "cam-orient", "on": true, "facing": facing ? "front" : "back"])
            onChange()
            return
        }
        w.close()
    }

    /// The phone's report of how it's held: turn the picture to stand upright (mirrored for the front camera).
    func setRotation(_ degrees: Int, mirror: Bool) {
        rotation = degrees
        window?.setCameraRotation(degrees, mirror: mirror)
    }

    private func closeWhenEnded(_ stream: PhoneStream, _ w: PhoneWindow) {
        stream.onEnded = { [weak self, weak w] _ in
            guard self?.switching != true else { return }
            w?.close()
        }
    }

    func stop() { window?.close() }

    func takePhoto() {
        guard let jpeg = decoder?.snapshotJPEG(rotation: rotation) else { onPhoto(nil); return }
        let url = CaptureFiles.url(in: .downloadsDirectory, prefix: "Phone Photo", ext: "jpg")
        do {
            try jpeg.write(to: url)
            onPhoto(url)
        } catch {
            onPhoto(nil)
        }
    }
}
