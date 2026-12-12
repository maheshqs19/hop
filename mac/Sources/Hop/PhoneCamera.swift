import AppKit

/// The phone's camera in a window on the Mac (Android 12+), with Take Photo (Space) and Switch Camera.
/// Useful as a document camera, or captured by OBS or screen sharing. It isn't a system camera for Zoom or FaceTime:
/// that needs a macOS camera extension, which needs a paid Apple developer account to sign.
@MainActor
final class PhoneCamera {
    private var window: PhoneWindow?
    private var decoder: FrameDecoder?
    private(set) var front = false
    var isRunning: Bool { window != nil }
    var onChange: () -> Void = {}
    /** The window is up with a live picture. */
    var onShown: () -> Void = {}
    /** A photo was saved (or nil if there was no picture yet). */
    var onPhoto: (URL?) -> Void = { _ in }
    /** It couldn't start (e.g. no cable or wireless debugging, or Android older than 12). */
    var onFailed: () -> Void = {}

    func start(phoneIP: String?, title: String, front: Bool = false) async throws {
        window?.close()
        self.front = front
        let stream = try await Mirror.openStream(phoneIP: phoneIP, camera: front ? "front" : "back")
        let d = FrameDecoder()
        stream.decoder = d
        decoder = d
        let w = PhoneWindow(stream: stream, title: title, camera: true)
        w.onTakePhoto = { [weak self] in self?.takePhoto() }
        w.onSwitchCamera = { [weak self] in
            guard let self else { return }
            let other = !self.front
            Task { try? await self.start(phoneIP: phoneIP, title: title, front: other) }
        }
        w.onClose = { [weak self, weak w] in
            guard let self, self.window === w else { return }
            if w?.presented == false { self.onFailed() }
            self.window = nil
            self.decoder = nil
            self.onChange()
        }
        w.onShown = { [weak self] in self?.onShown(); self?.onChange() }
        stream.onEnded = { [weak w] _ in w?.close() }
        stream.start()
        window = w
        onChange()
        // The window stays hidden until the first picture; give up if none comes
        Task { [weak self, weak w] in
            try? await Task.sleep(for: .seconds(15))
            if let w, w.presented == false, self?.window === w { w.close() }
        }
    }

    func stop() { window?.close() }

    func takePhoto() {
        guard let jpeg = decoder?.snapshotJPEG() else { onPhoto(nil); return }
        let url = CaptureFiles.url(in: .downloadsDirectory, prefix: "Phone Photo", ext: "jpg")
        do {
            try jpeg.write(to: url)
            onPhoto(url)
        } catch {
            onPhoto(nil)
        }
    }
}
