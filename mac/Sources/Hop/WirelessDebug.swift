import Foundation

/// What the phone reports over the encrypted Hop link about Android's wireless debugging: the port it listens on
/// (it changes every time it starts) and whether the Mac is on the phone's own hotspot.
///
/// The phone window prefers this encrypted (TLS) wireless debugging. The old unencrypted `adb tcpip 5555` is only
/// used on the phone's own hotspot (a private, password-protected link between the two devices), or when the user
/// opts in with `defaults write com.phonemod.hop allowLegacyWireless -bool true`.
@MainActor
final class WirelessDebug {
    static let shared = WirelessDebug()

    /** Sends `{"t":"adb-wifi","enable":…}` to the phone; false when the Hop link is down. */
    var ask: (_ enable: Bool) -> Bool = { _ in false }

    /** Wireless debugging's port, from the phone (or read over USB). nil: unknown or off. */
    private(set) var port: Int?
    /** The Mac reaches the phone through the phone's own hotspot. */
    private(set) var phoneHotspot = false
    /** The connected phone's Hop app knows this message (it reports once on connecting); older ones never answer. */
    private var phoneAnswers = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    var allowLegacy: Bool { phoneHotspot || UserDefaults.standard.bool(forKey: "allowLegacyWireless") }

    func phoneReported(port: Int?, hotspot: Bool) {
        self.port = (port ?? 0) > 0 ? port : nil
        phoneHotspot = hotspot
        phoneAnswers = true
        resumeWaiters()
    }

    /** Read straight from the phone while the cable is in. */
    func usbSaw(port: Int) { self.port = port }

    func linkDown() {
        phoneHotspot = false
        phoneAnswers = false
        resumeWaiters()
    }

    /// Asks the phone for its current port and waits briefly for the answer. With `enable` the phone also switches
    /// wireless debugging on if it's off (only done for a window the user opened or brought near, never in the background).
    func refresh(enable: Bool) async -> Int? {
        // Switching it on (Android may first ask the user about this Wi-Fi) and finding the new port can take the
        // phone several seconds; just reporting is quicker
        let timeout: Double = enable ? 10 : 4.5
        guard phoneAnswers, ask(enable) else { return port }
        let id = UUID()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[id] = c
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                self.waiters.removeValue(forKey: id)?.resume() // no answer in time: go on with what we know
            }
        }
        return port
    }

    private func resumeWaiters() {
        let w = waiters
        waiters = [:]
        w.values.forEach { $0.resume() }
    }
}
