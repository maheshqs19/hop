import AppKit
import CoreWLAN
import WebKit

// MARK: - Phone audio on the Mac

/// The phone's sound plays through the Mac (like AirPlay to Mac): music, videos, podcasts. No window and no picture,
/// just audio, over USB or Wi-Fi. Android 13+ stops playing it on the phone meanwhile.
@MainActor
final class PhoneAudio {
    private var stream: PhoneStream?
    var isOn: Bool { stream != nil }
    var onChange: () -> Void = {}
    var onEnded: (String?) -> Void = { _ in }

    func start(phoneIP: String?) async throws {
        guard stream == nil else { return }
        let s = try await Mirror.openStream(phoneIP: phoneIP, audioOnly: true)
        s.onEnded = { [weak self, weak s] error in
            guard let self, self.stream === s else { return }
            self.stream = nil
            self.onEnded(error)
            self.onChange()
        }
        s.start()
        stream = s
        onChange()
    }

    func stop() {
        stream?.stop()
        stream = nil
        onChange()
    }
}

// MARK: - Phone as a USB webcam

/// Android's own USB webcam mode (Android 14 QPR1+, on phones that support it, Pixel 6 and later included): the phone
/// becomes an ordinary camera for FaceTime, Zoom, Teams and every other app. Needs the cable; Android shows its own
/// preview on the phone, where you pick the front or back camera and zoom.
@MainActor
enum PhoneWebcam {
    enum Outcome { case started, needsCable, unsupported, refused }

    static func start(phoneIP: String?) async -> Outcome {
        guard let serial = await Mirror.usbSerial() else { return .needsCable }
        func shell(_ cmd: [String]) async -> String {
            (await Mirror.adbRun(["-s", serial, "shell"] + cmd) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Android 14+ webcam mode is the system's DeviceAsWebcam service, switched on by the phone maker. Phones
        // signal it differently, so either the flag or the service being installed counts.
        let sdk = Int(await shell(["getprop", "ro.build.version.sdk"])) ?? 0
        let flag = await shell(["getprop", "ro.usb.uvc.enabled"])
        let service = await shell(["pm", "path", "com.android.DeviceAsWebcam"])
        guard sdk >= 34, flag == "true" || service.contains("package:") else { return .unsupported }
        // The phone stops being a debugging device on USB while it's a webcam (wireless debugging still works)
        _ = await shell(["svc", "usb", "setFunctions", "uvc"])
        // Check it took, over wireless debugging when that's up (USB debugging has just gone)
        try? await Task.sleep(for: .seconds(2))
        if let now = await Mirror.phoneShell(phoneIP: phoneIP, quick: true, ["svc", "usb", "getFunctions", "2>&1"]),
           !now.isEmpty, !now.lowercased().contains("uvc") {
            return .refused
        }
        return .started
    }

    /// Back to normal USB (charging plus debugging). Needs wireless debugging, since USB debugging is off meanwhile;
    /// otherwise unplugging the phone, or its own "USB webcam" notification, does it.
    static func stop(phoneIP: String?) async -> Bool {
        await Mirror.phoneShell(phoneIP: phoneIP, ["svc", "usb", "setFunctions"]) != nil
    }
}

// MARK: - Messages

/// Your phone's conversations on the Mac, with SMS, MMS and RCS (chat features, group chats, photos, typing), using
/// Google Messages for Web in a window of its own. Pair once with the QR code; it stays paired.
/// Its own web notifications are off: Hop's banners already show new messages.
@MainActor
final class MessagesWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow?
    private var web: WKWebView?
    var isOpen: Bool { window != nil }
    var onChange: () -> Void = {}
    private static let home = URL(string: "https://messages.google.com/web/conversations")!

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // keeps the pairing between launches
        let web = WKWebView(frame: .zero, configuration: config)
        // Messages for Web supports Safari; say so, so it doesn't ask for another browser
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        web.navigationDelegate = self
        web.uiDelegate = self
        web.load(URLRequest(url: Self.home))

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Messages"
        w.minSize = NSSize(width: 640, height: 480)
        w.contentView = web
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.tabbingMode = .disallowed
        if !w.setFrameUsingName("HopMessages") { w.center() }
        _ = w.setFrameAutosaveName("HopMessages")
        window = w
        self.web = web
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        onChange()
    }

    func close() { window?.close() }

    /// Closing frees the page (it's heavy); the pairing is kept, so it opens straight into your chats next time.
    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            web?.stopLoading()
            web = nil
            window = nil
            onChange()
        }
    }

    /// Links in messages open in your browser, not inside the Messages window.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
           !(url.host ?? "").hasSuffix("messages.google.com") {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    /// Attaching a photo or file to a message.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : nil
    }
}

// MARK: - Live Activities

/// Ongoing phone activities in the Mac's menu bar, like Live Activities: navigation, a delivery or ride on its way,
/// a download's progress, a timer or stopwatch, a workout. The newest shows in the menu bar; click for all of them.
/// It disappears by itself when the activity ends on the phone.
@MainActor
final class LiveActivities: NSObject {
    struct Activity {
        var key: String, app: String, title: String, text: String
        var progress: Double?
        var category: String
        /** A running clock: counts up from, or down to, this moment. */
        var clock: Date?
        var countdown: Bool
        var updated: Date
    }

    var onOpen: (String) -> Void = { _ in }
    private var activities: [String: Activity] = [:]
    private var statusItem: NSStatusItem?
    private var ticker: Timer?

    func update(_ json: [String: Any]) {
        guard let key = json["key"] as? String else { return }
        let progress = (json["progress"] as? NSNumber)?.doubleValue ?? -1
        let when = (json["when"] as? NSNumber)?.doubleValue ?? 0
        let chrono = json["chrono"] as? Bool ?? false
        activities[key] = Activity(
            key: key, app: json["app"] as? String ?? "", title: json["title"] as? String ?? "",
            text: json["text"] as? String ?? "", progress: progress >= 0 ? min(1, progress) : nil,
            category: json["category"] as? String ?? "",
            clock: chrono && when > 0 ? Date(timeIntervalSince1970: when / 1000) : nil,
            countdown: json["countdown"] as? Bool ?? false, updated: Date())
        render()
    }

    func end(_ key: String) {
        activities.removeValue(forKey: key)
        render()
    }

    func clear() {
        activities.removeAll()
        render()
    }

    private var newest: Activity? { activities.values.max { $0.updated < $1.updated } }

    private func render() {
        guard let a = newest else {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
            ticker?.invalidate()
            ticker = nil
            return
        }
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        let image = NSImage(systemSymbolName: Self.symbol(for: a.category, clock: a.clock != nil), accessibilityDescription: a.app)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.title = " " + Self.short(a)
        item.button?.toolTip = [a.app, a.title, a.text].filter { !$0.isEmpty }.joined(separator: " · ")
        item.menu = menu()
        // A running clock ticks once a second, only while one is showing
        if a.clock != nil, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else if a.clock == nil {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private func tick() {
        guard let a = newest else { return }
        statusItem?.button?.title = " " + Self.short(a)
    }

    private func menu() -> NSMenu {
        let m = NSMenu()
        for a in activities.values.sorted(by: { $0.updated > $1.updated }) {
            let title = [a.title, a.text].filter { !$0.isEmpty }.joined(separator: " — ")
            let entry = NSMenuItem(title: "\(a.app): \(title)", action: #selector(openClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = a.key
            entry.image = NSImage(systemSymbolName: Self.symbol(for: a.category, clock: a.clock != nil), accessibilityDescription: nil)
            if let p = a.progress { entry.title += "  \(Int(p * 100))%" }
            m.addItem(entry)
        }
        return m
    }

    @objc private func openClicked(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { onOpen(key) }
    }

    /// What fits in the menu bar: the clock, the progress, or the shortest useful words.
    private static func short(_ a: Activity) -> String {
        if let clock = a.clock {
            let seconds = max(0, Int(a.countdown ? clock.timeIntervalSinceNow : -clock.timeIntervalSinceNow))
            let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
            let time = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
            return a.title.isEmpty ? time : "\(clip(a.title, 14)) \(time)"
        }
        let words = clip(a.text.isEmpty ? a.title : a.text, 26)
        if let p = a.progress { return "\(clip(words, 18)) \(Int(p * 100))%" }
        return words.isEmpty ? a.app : words
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    private static func symbol(for category: String, clock: Bool) -> String {
        switch category {
        case "navigation": return "arrow.triangle.turn.up.right.diamond.fill"
        case "workout": return "figure.run"
        case "location_sharing": return "location.fill"
        case "stopwatch": return "stopwatch"
        case "progress": return "arrow.down.circle"
        default: return clock ? "timer" : "dot.radiowaves.left.and.right"
        }
    }
}

// MARK: - The Hop helper

/// Starts the Hop helper on the phone (see the Android app's helper/HopHelper.kt): a tiny background program,
/// running as Android's shell user, that lets Hop switch the hotspot on with zero taps and send clipboard images and
/// text to the Mac without tapping anything. It needs a debugging connection (USB or wireless) to start, runs until
/// the phone restarts, and costs nothing while idle. Hop checks on it now and then, never more than every 10 minutes.
@MainActor
final class PhoneHelper {
    var phoneIP: () -> String? = { nil }
    private(set) var running = false
    /// Why the last start didn't work, in a few words (shown in the menu); nil when it's running or untried.
    private(set) var problem: String?
    private var lastCheck: Date?
    private var checking = false
    private static let folder = "/sdcard/Android/data/com.phonemod.hop/files/helper"

    /// Starts the helper if it isn't running. Without `force`, at most every 10 minutes once the phone was reachable;
    /// an attempt that couldn't reach the phone doesn't count, so plugging in later is picked up straight away.
    func ensure(force: Bool = false) async {
        if checking { return }
        if !force, let t = lastCheck, Date().timeIntervalSince(t) < 600 { return }
        checking = true
        defer { checking = false }
        let ip = phoneIP()
        // Hop's APK on the phone: the helper runs from it, so a Hop update means a fresh helper
        guard let paths = await Mirror.phoneShell(phoneIP: ip, wake: true, ["pm", "path", "com.phonemod.hop"]) else {
            running = false; problem = "no debugging connection: plug in by USB"; return
        }
        lastCheck = Date()
        guard let apk = paths.split(separator: "\n").map({ $0.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasSuffix("base.apk") }) else { running = false; problem = "Hop isn't installed on the phone"; return }
        let pid = (await Mirror.phoneShell(phoneIP: ip, ["pidof", "hop-helper"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let known = UserDefaults.standard.string(forKey: "helperAPK")
        if !pid.isEmpty, known == apk { running = true; problem = nil; return }
        if !pid.isEmpty { _ = await Mirror.phoneShell(phoneIP: ip, ["kill", pid]) }
        _ = await Mirror.phoneShell(phoneIP: ip, ["mkdir", "-p", Self.folder])
        // Detached (setsid), so it keeps running after the debugging connection closes. Its output goes to a log
        // next to its command file, so a failed start can say why.
        let log = "\(Self.folder)/helper.log"
        let start = "CLASSPATH=\(apk) setsid app_process /system/bin --nice-name=hop-helper com.phonemod.hop.helper.HopHelper "
            + "\(Self.folder) </dev/null >\(log) 2>&1 &"
        _ = await Mirror.phoneShell(phoneIP: ip, [start])
        try? await Task.sleep(for: .seconds(1.5))
        let now = (await Mirror.phoneShell(phoneIP: ip, ["pidof", "hop-helper"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        running = !now.isEmpty
        if running {
            problem = nil
            UserDefaults.standard.set(apk, forKey: "helperAPK")
        } else {
            // The last meaningful line of what it printed (usually the exception)
            let out = await Mirror.phoneShell(phoneIP: ip, ["tail", "-n", "20", log]) ?? ""
            let line = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { $0.contains("Exception") || $0.contains("Error") }) ?? out.split(separator: "\n").last.map(String.init)
            problem = "it stopped: " + String((line ?? "no output").prefix(120))
            UserDefaults.standard.set(out, forKey: "helperLastLog")
        }
    }

    func forget() { lastCheck = nil; running = false }
}

// MARK: - Joining the phone's hotspot

/// After the phone switches its hotspot on, joins it straight away if the Mac knows its name (learned the last time
/// the Mac was on it); macOS's own auto-join of known networks covers the rest.
enum HotspotJoin {
    /// Remembers the network the Mac is on while it's the phone's hotspot. macOS only reveals network names to apps
    /// with Location access, so this may stay unknown; that's fine.
    static func learn() {
        if let ssid = CWWiFiClient.shared().interface()?.ssid(), !ssid.isEmpty {
            UserDefaults.standard.set(ssid, forKey: "phoneHotspotSSID")
        }
    }

    /// Tries to join the remembered hotspot (its password is in the Mac's keychain from the first time).
    static func join() async {
        guard let ssid = UserDefaults.standard.string(forKey: "phoneHotspotSSID"),
              let wifi = CWWiFiClient.shared().interface(), wifi.ssid() != ssid,
              let device = wifi.interfaceName else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = ["-setairportnetwork", device, ssid]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
