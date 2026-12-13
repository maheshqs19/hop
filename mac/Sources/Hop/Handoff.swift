import AppKit

/// Handoff for web pages, both ways.
///
/// Phone → Mac: while you're reading a page in Chrome (or another Chromium browser) on the phone, a small icon appears
/// in the Mac's menu bar, like the Handoff icon in the Dock; click it and the same page opens in your Mac's browser.
/// Chrome shares its open tabs with a debugging computer (that's how chrome://inspect works), so Hop asks it over adb.
///
/// Mac → phone: "Continue on Phone" sends the page open in Safari, Chrome, Arc, Edge or Brave to the phone's browser.
///
/// It's economical: one light check every few seconds, only while the phone is connected and you're using the Mac.
@MainActor
final class Handoff: NSObject {
    struct Page: Equatable { let title: String; let url: URL }

    var phoneIP: () -> String? = { nil }
    var onChange: () -> Void = {}
    /** Sends text over the Hop link (the phone offers to open a link); fallback when adb can't open it directly. */
    var sendText: (String) -> Bool = { _ in false }

    private(set) var fromPhone: Page?
    private var dismissed: URL?
    private var timer: Timer?
    private var busy = false
    private var statusItem: NSStatusItem?
    /** adb forwards to each browser's DevTools socket, reused between checks. */
    private var forwards: [String: Int] = [:]

    // MARK: lifecycle

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer?.tolerance = 2 // let macOS bundle the wake-ups
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        forwards.removeAll()
        set(nil)
    }

    // MARK: phone → Mac

    private func check() {
        guard !busy else { return }
        // Only while you're at the Mac: no point watching the phone when nobody's looking
        let idle = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        guard idle < 90 else { return }
        busy = true
        Task {
            defer { busy = false }
            set(await currentPhonePage())
        }
    }

    /// The page in front on the phone, if a browser is in front.
    private func currentPhonePage() async -> Page? {
        let ip = phoneIP()
        // Only over a debugging connection that's already up: checking never wakes the phone or changes its setup
        guard let top = await Mirror.phoneShell(phoneIP: ip, quick: true, ["dumpsys", "activity", "activities", "|", "grep", "-m1", "-E",
                                                                             "'topResumedActivity|mResumedActivity'"]),
              let pkg = Self.package(in: top) else { return nil }
        for socket in Self.devtoolsSockets(for: pkg) {
            guard let port = await forward(socket, ip: ip) else { continue }
            // Who's answering: forks can use Chrome's socket name, and with two browsers open it may be the other one
            guard let answer = await Self.browserPackage(port: port) else { forwards[socket] = nil; continue }
            if let owner = answer, owner != pkg { continue }
            guard let tabs = await Self.tabs(port: port) else { forwards[socket] = nil; continue }
            // The browser lists every tab; the one in front is the visible one
            for tab in tabs.prefix(6) {
                if await Self.isVisible(tab.socket) { return tab.page }
            }
            return tabs.first?.page
        }
        return nil
    }

    private func forward(_ socket: String, ip: String?) async -> Int? {
        if let port = forwards[socket] { return port }
        // tcp:0 lets adb pick a free port and print it
        guard let out = await Mirror.phoneADB(phoneIP: ip, quick: true, ["forward", "tcp:0", "localabstract:\(socket)"]),
              let port = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        forwards[socket] = port
        return port
    }

    private func set(_ page: Page?) {
        let page = page?.url == dismissed ? nil : page
        guard page != fromPhone else { return }
        fromPhone = page
        renderIcon()
        onChange()
    }

    /// Opens the phone's page on the Mac.
    func openOnMac() {
        guard let page = fromPhone else { return }
        NSWorkspace.shared.open(page.url)
        dismissed = page.url // don't offer the same page again straight away
        set(nil)
    }

    private func renderIcon() {
        guard let page = fromPhone else {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
            statusItem = nil
            return
        }
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        let image = NSImage(systemSymbolName: "safari", accessibilityDescription: "Continue on Mac")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Continue on Mac: \(page.title)"
        item.button?.target = self
        item.button?.action = #selector(iconClicked)
    }

    @objc private func iconClicked() { openOnMac() }

    // MARK: Mac → phone

    /// The browsers whose front page Hop can read, by bundle id, with the AppleScript that reads it.
    private static let browsers: [String: String] = [
        "com.apple.Safari": "tell application id \"com.apple.Safari\" to get {URL, name} of front document",
        "com.google.Chrome": "tell application id \"com.google.Chrome\" to get {URL, title} of active tab of front window",
        "company.thebrowser.Browser": "tell application id \"company.thebrowser.Browser\" to get {URL, title} of active tab of front window",
        "com.microsoft.edgemac": "tell application id \"com.microsoft.edgemac\" to get {URL, title} of active tab of front window",
        "com.brave.Browser": "tell application id \"com.brave.Browser\" to get {URL, title} of active tab of front window",
    ]

    /// The browser in front on the Mac, if Hop can read its page.
    static var frontBrowser: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, browsers[id] != nil else { return nil }
        return app
    }

    /// Sends the front browser's page to the phone and opens it there. macOS asks once for permission to read it.
    func continueOnPhone() async -> Bool {
        guard let id = Self.frontBrowser?.bundleIdentifier, let source = Self.browsers[id] else { return false }
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil,
              let urlString = result.atIndex(1)?.stringValue, let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        // Opened straight in the phone's browser over adb; otherwise the phone shows a notification to open it
        let quoted = "'" + url.absoluteString.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let out = await Mirror.phoneShell(phoneIP: phoneIP(), ["am", "start", "-a", "android.intent.action.VIEW", "-d", quoted])
        if let out, !out.contains("Error") { return true }
        return sendText(url.absoluteString)
    }

    // MARK: helpers

    /// "topResumedActivity=ActivityRecord{1a2b u0 com.android.chrome/org.chromium...}" → "com.android.chrome"
    private static func package(in line: String) -> String? {
        guard let r = line.range(of: #"u\d+ ([A-Za-z0-9_.]+)/"#, options: .regularExpression) else { return nil }
        let match = String(line[r])
        return match.split(separator: " ").last.map { String($0.dropLast()) }
    }

    /// Where a Chromium browser's DevTools listen. Chrome (all channels) uses "chrome_devtools_remote"; forks either
    /// name it after themselves or keep Chrome's name (Edge does), so they get both, checked by `browserPackage`.
    private static func devtoolsSockets(for pkg: String) -> [String] {
        if pkg == "com.android.chrome" || pkg.hasPrefix("com.chrome.") { return ["chrome_devtools_remote"] }
        let forks = ["com.microsoft.emmx", "com.brave.browser", "com.vivaldi.browser", "com.kiwibrowser.browser",
                     "org.chromium.chrome", "com.opera.browser", "com.sec.android.app.sbrowser"]
        guard forks.contains(where: { pkg.hasPrefix($0) }) else { return [] }
        return ["\(pkg)_devtools_remote", "chrome_devtools_remote"]
    }

    /// The Android package of the browser behind a forwarded DevTools port, from /json/version's "Android-Package".
    /// nil: nothing answered. .some(nil): it answered without saying (accepted as the browser in front).
    private static func browserPackage(port: Int) async -> String?? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json/version") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return .some(json["Android-Package"] as? String)
    }

    private struct Tab { let page: Page; let socket: URL? }

    private static func tabs(port: Int) async -> [Tab]? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/json/list") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.compactMap { t in
            guard t["type"] as? String == "page", let s = t["url"] as? String, let u = URL(string: s),
                  ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
            let title = (t["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? u.host ?? s
            return Tab(page: Page(title: title, url: u), socket: (t["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:)))
        }
    }

    /// Asks one tab whether it's the one on screen.
    private static func isVisible(_ socket: URL?) async -> Bool {
        guard let socket else { return false }
        let task = URLSession.shared.webSocketTask(with: socket)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        let ask = #"{"id":1,"method":"Runtime.evaluate","params":{"expression":"document.visibilityState"}}"#
        do {
            try await task.send(.string(ask))
            let reply: URLSessionWebSocketTask.Message = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                group.addTask { try await task.receive() }
                group.addTask { try await Task.sleep(for: .seconds(1.5)); throw URLError(.timedOut) }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            if case .string(let text) = reply { return text.contains("\"visible\"") }
        } catch {}
        return false
    }
}
