import AppKit

/// Shows the phone's screen in Hop's own phone-shaped window. Uses scrcpy's on-phone server and adb (both bundled in
/// Hop.app, with Homebrew's as the fallback). Prefers the USB cable; otherwise Android's encrypted wireless debugging, which only
/// accepts computers the phone has already approved for debugging.
@MainActor
final class Mirror {
    /// Homebrew's prefix: /opt/homebrew on Apple silicon, /usr/local on Intel
    private static let prefix = ["/opt/homebrew", "/usr/local"]
        .first { FileManager.default.fileExists(atPath: "\($0)/bin/adb") || FileManager.default.fileExists(atPath: "\($0)/Cellar/scrcpy") }
        ?? "/opt/homebrew"

    /// adb: the copy bundled in Hop.app (build.sh), else Homebrew's (`brew install android-platform-tools`) or Android
    /// Studio's SDK. A Hop.app downloaded from GitHub carries the quarantine flag on everything inside it; once the user
    /// has opened Hop, the bundled adb is cleared too, so macOS doesn't stop it when Hop runs it.
    private static let adbPath: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/adb").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            removexattr(bundled, "com.apple.quarantine", 0)
            return bundled
        }
        return ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", "\(home)/Library/Android/sdk/platform-tools/adb"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()
    private var window: PhoneWindow?
    /** Showing, or still connecting. */
    var isRunning: Bool { window != nil }
    var onChange: () -> Void = {}
    /** The window is up with a live picture. */
    var onShown: () -> Void = {}
    /** It didn't get as far as showing a picture. */
    var onFailed: () -> Void = {}
    /** The user closed the window themselves. */
    var onUserClosed: () -> Void = {}
    /** Files dropped onto the phone window, with that window's connection (to copy over directly if needed). */
    var onDropFiles: ([URL], PhoneStream) -> Void = { _, _ in }

    static var isInstalled: Bool { serverJar != nil && adbPath != nil }

    /// scrcpy's server jar and its version, which the server checks against what we pass.
    /// The copy bundled in Hop.app comes first: its version is pinned and checked at build time (build.sh), so a
    /// scrcpy update can't change the protocol under Hop. Homebrew's is the fallback for builds without it.
    private static var serverJar: (path: String, version: String)? {
        if let res = Bundle.main.resourcePath {
            let path = "\(res)/scrcpy-server"
            let version = (try? String(contentsOfFile: "\(res)/scrcpy-server.version", encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !version.isEmpty, FileManager.default.fileExists(atPath: path) { return (path, version) }
        }
        let cellar = "\(prefix)/Cellar/scrcpy"
        // Numeric order, so 10.0 sorts after 5.1
        guard let dir = (try? FileManager.default.contentsOfDirectory(atPath: cellar))?
            .sorted(by: { $0.compare($1, options: .numeric) == .orderedAscending }).last else { return nil }
        let path = "\(cellar)/\(dir)/share/scrcpy/scrcpy-server"
        // "5.1_1" is Homebrew's rebuild 1 of scrcpy 5.1; the server only knows itself as "5.1"
        let version = dir.components(separatedBy: "_")[0]
        return FileManager.default.fileExists(atPath: path) ? (path, version) : nil
    }

    enum Failure: Error { case notInstalled, noPhone }

    /// A connection to the phone (not started yet). `phoneIP` is the address of the phone's Hop
    /// connection, used when there's no cable.
    static func openStream(phoneIP: String?, newDisplay: String? = nil, controlOnly: Bool = false, camera: String? = nil,
                           audioOnly: Bool = false) async throws -> PhoneStream {
        guard let jar = serverJar, let adb = adbPath else { throw Failure.notInstalled }
        // A background connection never changes the phone's debugging setup (and never makes the phone ask the user anything)
        let serial = try await findPhone(adb: adb, phoneIP: phoneIP, setUpWireless: !controlOnly)
        return PhoneStream(config: .init(serial: serial, adb: adb, serverJar: jar.path, serverVersion: jar.version,
                                         wireless: serial.contains(":"), newDisplay: newDisplay, controlOnly: controlOnly,
                                         camera: camera, audioOnly: audioOnly))
    }

    // MARK: commands on the phone

    /// Runs a shell command on the phone over adb (USB, or wireless debugging at the address the Hop link vouches
    /// for), without changing the phone's debugging setup. nil when the phone can't be reached that way.
    /// With `quick`, only a connection that's already up is used (nothing is asked of the phone): for background checks.
    /// With `wake`, the phone may switch wireless debugging on for it (as opening the phone window does).
    @discardableResult
    static func phoneShell(phoneIP: String?, quick: Bool = false, wake: Bool = false, _ args: [String]) async -> String? {
        guard let adb = adbPath, let serial = await target(adb: adb, phoneIP: phoneIP, quick: quick, wake: wake) else { return nil }
        return try? await run(adb, ["-s", serial, "shell"] + args)
    }

    private static func target(adb: String, phoneIP: String?, quick: Bool, wake: Bool = false) async -> String? {
        if !quick { return try? await findPhone(adb: adb, phoneIP: phoneIP, setUpWireless: wake) }
        guard let out = try? await run(adb, ["devices"]) else { return nil }
        let devices = out.split(separator: "\n").dropFirst().compactMap { line -> String? in
            let cols = line.split(separator: "\t")
            return cols.count == 2 && cols[1] == "device" ? String(cols[0]) : nil
        }
        if let usb = devices.first(where: isUSB) { return usb }
        guard let ip = phoneIP else { return nil }
        return devices.first { $0.hasPrefix("\(ip):") }
    }

    /// The phone connected by USB cable, if any (webcam mode needs the cable).
    static func usbSerial() async -> String? {
        guard let adb = adbPath, let out = try? await run(adb, ["devices"]) else { return nil }
        return out.split(separator: "\n").dropFirst().compactMap { line -> String? in
            let cols = line.split(separator: "\t")
            return cols.count == 2 && cols[1] == "device" ? String(cols[0]) : nil
        }.first(where: isUSB)
    }

    /// Runs adb with these arguments for a phone found as above (e.g. to forward a port). nil when unreachable.
    static func phoneADB(phoneIP: String?, quick: Bool = false, _ args: [String]) async -> String? {
        guard let adb = adbPath, let serial = await target(adb: adb, phoneIP: phoneIP, quick: quick) else { return nil }
        return try? await run(adb, ["-s", serial] + args)
    }

    /// adb itself, for commands aimed at a known serial.
    static func adbRun(_ args: [String]) async -> String? {
        guard let adb = adbPath else { return nil }
        return try? await run(adb, args)
    }

    // MARK: recording

    /** Called when a recording has been saved (true) or couldn't be (false). */
    var onRecordingFinished: (URL, Bool) -> Void = { _, _ in }
    var isRecording: Bool { window?.phoneStream.recorder != nil }

    /// Records the phone window (or dock mode) to Movies as an MP4. Returns false if nothing is showing.
    @discardableResult
    func startRecording() -> Bool {
        guard let w = window, w.presented, w.phoneStream.recorder == nil else { return false }
        let r = Recorder(url: CaptureFiles.url(in: .moviesDirectory, prefix: "Phone Recording", ext: "mp4"))
        r.onFinished = { [weak self] url, ok in self?.onRecordingFinished(url, ok); self?.onChange() }
        w.phoneStream.recorder = r
        w.phoneStream.resetVideo() // a full picture now, so the recording starts at once
        onChange()
        return true
    }

    func stopRecording() {
        guard let stream = window?.phoneStream, let r = stream.recorder else { return }
        stream.recorder = nil
        r.stop()
        onChange()
    }

    /// Shows the phone in Hop's phone-shaped window, or with `dock` its desktop in a big Mac window.
    func start(phoneIP: String?, title: String, dock: Bool = false) async throws {
        if let window, window.isVisible {
            if window.isDock == dock { window.makeKeyAndOrderFront(nil); return }
            window.close() // switching between phone and dock
        }
        let stream = try await Self.openStream(phoneIP: phoneIP, newDisplay: dock ? Self.dockDisplaySize() : nil)
        let w = PhoneWindow(stream: stream, title: title, dock: dock)
        w.onClose = { [weak self, weak w] in
            guard let self, self.window === w else { return }
            self.window = nil
            if w?.presented == false { self.onFailed() }
            if w?.closedByUser == true { self.onUserClosed() }
            self.onChange()
        }
        w.onShown = { [weak self] in self?.onShown(); self?.onChange() }
        w.onDropFiles = { [weak self, weak stream] urls in
            guard let self, let stream else { return }
            self.onDropFiles(urls, stream)
        }
        stream.onEnded = { [weak w] _ in w?.close() }
        stream.start()
        window = w
        if let app = pendingApp { pendingApp = nil; w.startApp(app) }
        onChange()
        // The window stays hidden until the first picture; give up if none comes
        Task { [weak self, weak w] in
            try? await Task.sleep(for: .seconds(15))
            if let w, w.presented == false, self?.window === w { w.close() }
        }
    }

    func stop() {
        window?.close()
    }

    func focus() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    var isDock: Bool { window?.isDock == true }

    /** An app to open on the phone once the window is up. */
    private var pendingApp: String?

    /// Opens an app on the phone inside Hop's window (opening the window first if needed is up to the caller).
    func openApp(_ package: String) {
        if let window { window.startApp(package) } else { pendingApp = package }
    }
    var isShowing: Bool { window?.presented == true }

    /// A desktop display shaped like this Mac's screen, about 1920 pixels wide.
    private static func dockDisplaySize() -> String {
        let f = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1512, height: 945)
        let w = 1920, h = Int(Double(w) * f.height / f.width) / 8 * 8
        return "\(w)x\(h)/200"
    }

    // MARK: adb

    /// A USB serial. Wireless ones are "ip:port", or "adb-…._adb-tls-connect._tcp" when adb found them by itself.
    /// Emulators also show up as bare serials ("emulator-5554") but are never the user's phone.
    private static func isUSB(_ serial: String) -> Bool {
        !serial.contains(":") && !serial.contains("._adb-tls-") && !serial.hasPrefix("emulator-")
    }

    private static func findPhone(adb: String, phoneIP: String?, setUpWireless: Bool = true) async throws -> String {
        let devices = try await run(adb, ["devices"])
            .split(separator: "\n").dropFirst()
            .compactMap { line -> String? in
                let cols = line.split(separator: "\t")
                return cols.count == 2 && cols[1] == "device" ? String(cols[0]) : nil
            }
        if let usb = devices.first(where: isUSB) {
            if setUpWireless { await prepareWireless(adb: adb, usb: usb, phoneIP: phoneIP, devices: devices) }
            return usb
        }
        // Over Wi-Fi, only the address the encrypted Hop link reports for the paired phone. Guessing (the router, old
        // addresses, whatever adb found by itself) could hand the clipboard, files and typing to some other device.
        guard let ip = phoneIP else { throw Failure.noPhone }
        let wd = WirelessDebug.shared

        // 1. Encrypted wireless debugging (Android 11+), at the port the phone reports over the Hop link
        if let port = wd.port, devices.contains("\(ip):\(port)") { return "\(ip):\(port)" }
        var candidates: [Int] = []
        if let port = await wd.refresh(enable: setUpWireless) { candidates.append(port) }
        if let port = wd.port, !candidates.contains(port) { candidates.append(port) }
        // The phone couldn't tell (some phones hide the port from apps): ask adb's own network discovery
        if candidates.isEmpty, let port = await mdnsPort(adb: adb, ip: ip) { candidates.append(port) }
        for port in candidates {
            let target = "\(ip):\(port)"
            if devices.contains(target) { return target }
            if await connect(adb: adb, target) { return target }
        }

        // 2. The old unencrypted wireless adb, only where that's safe (see WirelessDebug)
        if wd.allowLegacy {
            let target = "\(ip):5555"
            if devices.contains(target) { return target }
            if await connect(adb: adb, target) { return target }
        }
        throw Failure.noPhone
    }

    /// While the cable is in, set up wireless use for next time.
    private static func prepareWireless(adb: String, usb: String, phoneIP: String?, devices: [String]) async {
        let wd = WirelessDebug.shared
        // Lets Hop on the phone switch wireless debugging back on by itself later (after a restart or on another
        // Wi-Fi), when this Mac asks over the encrypted link. Apps can't get this permission any other way.
        _ = try? await run(adb, ["-s", usb, "shell", "pm", "grant", "com.phonemod.hop", "android.permission.WRITE_SECURE_SETTINGS"])
        guard let ip = phoneIP else { return } // not on the same Wi-Fi as the Mac right now

        if !wd.phoneHotspot {
            // Android 11+ wireless debugging: encrypted, and it already trusts this Mac because USB debugging does.
            // Unlike `adb tcpip` it doesn't restart adb on the phone. Android asks once per Wi-Fi network.
            let on = (try? await run(adb, ["-s", usb, "shell", "settings", "get", "global", "adb_wifi_enabled"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
            if !on {
                _ = try? await run(adb, ["-s", usb, "shell", "settings", "put", "global", "adb_wifi_enabled", "1"])
                try? await Task.sleep(for: .seconds(1.5))
            }
            let port = Int((try? await run(adb, ["-s", usb, "shell", "getprop", "service.adb.tls.port"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            if port > 0 {
                wd.usbSaw(port: port)
                if !devices.contains("\(ip):\(port)") { _ = await connect(adb: adb, "\(ip):\(port)") }
                return
            }
        }
        // Wireless debugging can't run (e.g. the Mac is on the phone's hotspot): the old way, only where it's allowed.
        // This briefly restarts adb on the phone.
        if wd.allowLegacy, !devices.contains("\(ip):5555") {
            _ = try? await run(adb, ["-s", usb, "tcpip", "5555"])
            try? await Task.sleep(for: .seconds(2))
            _ = await connect(adb: adb, "\(ip):5555")
            _ = try? await run(adb, ["-s", usb, "wait-for-device"])
        }
    }

    private static func connect(adb: String, _ target: String) async -> Bool {
        var out = (try? await run(adb, ["connect", target])) ?? ""
        // macOS's local network privacy judges adb's background server as the app that started it. A server left
        // over from an earlier Hop build is refused ("No route to host") even though Hop is allowed, so start a
        // fresh one from this Hop and try once more.
        if out.contains("No route to host"), !restartedServer {
            restartedServer = true
            _ = try? await run(adb, ["kill-server"])
            _ = try? await run(adb, ["start-server"])
            out = (try? await run(adb, ["connect", target])) ?? ""
        }
        // "connected to …" or "already connected to …"; failures say "failed to connect" or "cannot connect"
        return out.contains("connected to")
    }
    private static var restartedServer = false

    /// At launch: if this is a different Hop build (or location) from the one that last ran, stop any adb server
    /// the old one left running, so the next one starts under this build's local network permission.
    static func freshServerAfterUpdate() async {
        guard let adb = adbPath, adb.hasPrefix(Bundle.main.bundlePath) else { return }
        let exe = Bundle.main.executablePath ?? ""
        let modified = (try? FileManager.default.attributesOfItem(atPath: exe)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let identity = "\(exe)|\(build)|\(Int(modified))"
        guard UserDefaults.standard.string(forKey: "adbServerOwner") != identity else { return }
        _ = try? await run(adb, ["kill-server"])
        UserDefaults.standard.set(identity, forKey: "adbServerOwner")
    }

    /// Wireless debugging's port for this address from adb's own mDNS discovery, e.g.
    /// "adb-R5CT123-AbCdEf\t_adb-tls-connect._tcp\t192.168.1.6:37099".
    private static func mdnsPort(adb: String, ip: String) async -> Int? {
        let out = (try? await run(adb, ["mdns", "services"])) ?? ""
        for line in out.split(separator: "\n") where line.contains("_adb-tls-connect") {
            guard let addr = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last else { continue }
            let parts = addr.split(separator: ":")
            if parts.count == 2, parts[0] == ip, let port = Int(parts[1]) { return port }
        }
        return nil
    }

    @discardableResult
    private static func run(_ adb: String, _ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: adb)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { _ in
                cont.resume(returning: String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
