# Changes from Hop 1.1.0

Two batches: **security and robustness** (first), then **new features** (below). Update **both** apps together
(see "Mixed versions"). Before releasing, bump the version: Actions → Release → Run workflow with `1.3.0` does both apps (or `./release.sh 1.3.0` on a Mac with Xcode).

## Security
- **Forward secrecy on the Hop link.** Each connection now does a one-off P-256 key exchange (CryptoKit on the Mac,
  the standard Java crypto on Android) and mixes it into the session key. A pairing key stolen later can't decrypt
  traffic recorded earlier. After the first v2 connection, both sides refuse the old handshake for that pairing, so it
  can't be downgraded. Files: `mac/Sources/Hop/Wire.swift`, `Server.swift`; `android/.../Wire.kt`, `HopLink.kt`.
- **Encrypted wireless debugging.** The phone window and clipboard no longer use the unencrypted `adb tcpip 5555`.
  They use Android 11+ Wireless debugging (TLS), which already trusts the Mac through USB debugging. Over USB, the Mac
  grants Hop `WRITE_SECURE_SETTINGS` once, so the phone can switch Wireless debugging back on after a restart or a
  Wi-Fi change when the paired Mac asks. Before, you had to plug in the cable again after every restart. Legacy mode
  remains only on the phone's own hotspot, or by opt-in. Files: `mac/.../Mirror.swift`, `WirelessDebug.swift`,
  `android/.../AdbWifi.kt`, `Inbox.kt`, `AndroidManifest.xml`.

## Robustness
- **Works with current scrcpy.** scrcpy 4.0 (May 2026) changed the video stream format, which Hop 1.1 doesn't
  understand, so the phone window very likely fails with today's `brew install scrcpy` (5.1). Hop now reads both
  formats (`PhoneStream.swift`).
- **scrcpy-server bundled and pinned** (v5.1, SHA-256 checked in `mac/build.sh`). Homebrew's scrcpy is no longer
  needed, only adb (`brew install android-platform-tools`). Also fixes Homebrew version folders like `5.1_1`, and
  version sorting (10.0 vs 5.1).
- **Reconnect after sleep.** The Mac restarts its listener and Bluetooth signal on wake. The phone reconnects as soon
  as it hears the Mac, instead of waiting out a back-off of up to 5 minutes (`Server.swift`, `Near.swift`, `Near.kt`).
- **Per-model window shape.** Corner rounding follows the model scrcpy reports (Pixel rounder than Galaxy).
  Values are eyeballed: tune them in `PhoneShape` (`PhoneWindow.swift`).

## Banners instead of the notch

All of Hop's on-screen messages (connection status, phone notifications with reply, incoming calls, codes, results)
now appear as **macOS-style banners at the top-right** of the screen you're using, just below the menu bar, instead of
an "island" at the notch. They work the same on external monitors and MacBook screens.
- Frosted card (`NSVisualEffectView`), follows Light and Dark mode, hairline edge (green while a call rings).
- Slides in from the right; swipe right with two fingers to dismiss; click a status message to dismiss it.
- The phone window grows out of, and shrinks back into, that top-right corner.
- Still hidden from screen sharing and recordings.
- Files: `ConnectHUD.swift` (rewritten; same API, so nothing else changed), `BannerCards.swift` (was `IslandCards.swift`).
- Not updated: the project website (`docs/index.html`) and the promo video script (`promo/promo.swift`) still show the notch.

## Continuity, closer to Apple's (latest batch)

| Feature | How it works | Needs |
|---|---|---|
| Continuity Camera: photo, scan, sketch, markup | macOS **Services** (right-click / app menu) and Hop's Camera menu → phone opens the camera, ML Kit document scanner or a drawing canvas by itself (adb `am start`, or a one-tap notification) → result inserted at the cursor or on the clipboard | Connected; adb makes it hands-free |
| Phone as webcam | `svc usb setFunctions uvc` (Android's own UVC webcam mode) | USB cable; Android 14 QPR1+ with webcam mode |
| Handoff | Phone → Mac: Chrome's DevTools tab list over adb (passive check every 5 s while you use the Mac, only over an existing debugging connection), Safari icon in the menu bar. Mac → phone: AppleScript reads the front browser page, adb opens it on the phone (or a notification) | Debugging connection; Automation permission once |
| Messages | Google Messages for Web in a WKWebView window, pairing kept; freed when closed | Phone online |
| Phone audio on Mac | scrcpy audio-only stream (raw PCM, short pre-roll buffer) | USB or wireless debugging |
| Sound over Wi-Fi | The phone window now carries raw audio over Wi-Fi too (1.5 Mbps), with a 120 ms buffer | — |
| Live Activities | Ongoing notifications with progress, a clock, or a live category → a menu-bar item (ticks only while a clock shows) | Notification access |
| Zero-tap hotspot | Hop helper calls Android's tethering service as the shell; the Mac joins via `networksetup` if it knows the network, else macOS auto-join | Hop helper running |
| Automatic clipboard (images too) | Hop helper's clipboard listener → app → encrypted link | Hop helper running |
| Copy to Mac | Share target putting an image or text on the Mac's clipboard | — |
| Native menu | Sections that appear only when relevant (Handoff, codes, now playing); Camera, Phone, Recent Photos and Settings submenus; SF Symbols | — |

New files: Mac `Continuity.swift`, `ContinuityCamera.swift`, `Handoff.swift`; Android `Capture.kt`, `Helper.kt`,
`helper/HopHelper.kt`. New dependency: `play-services-mlkit-document-scanner:16.0.0`.

## New features

| Feature | Mac | Phone | Needs |
|---|---|---|---|
| Screenshot handoff | `AppDelegate` (files with `kind`) | `Photos.kt` | Photos permission; "Send new screenshots" on |
| Recent photos menu | Menu → Recent Photos on Phone | `Photos.kt` | Photos permission |
| Image clipboard | `ClipboardSync` | `Inbox.kt` (FileProvider), `Handoff.kt` (tile) | Universal Clipboard on; phone→Mac via the tile |
| Phone camera window + Take Photo | `PhoneCamera.swift`, `Capture.swift` (FrameDecoder) | (scrcpy server) | Android 12+, USB or wireless debugging |
| Record phone screen | `Mirror.startRecording`, `Capture.swift` (Recorder) | — | Phone window open; saved to Movies |
| Now playing + controls | Menu section, `PhoneMediaKeys` | `Features.kt` MediaBridge | Notification access |
| Media keys → phone | `PhoneMediaKeys` (off by default) | — | Menu → Media Keys Control Phone |
| Type on phone | `KeyboardPanel.swift` (⌘K) | (scrcpy server) | USB or wireless debugging |
| Send SMS from Mac | `SMSCompose` | `Features.kt` SmsSender | "Send texts from Mac" (SMS permission) |
| Phone Do Not Disturb | Menu toggle | `Features.kt` DndBridge | Notification access |
| Find My Mac | `MacRinger` | Ring my Mac button | Connected |
| Lock Mac when phone leaves | `lockIfLeaving`, `MacLock` | — | Show Phone When It's Near on |
| Ask phone for hotspot | `NearSensor.requestHotspot` (Bluetooth) | `Near.kt`, HotspotPrompt | Near your Mac on the phone |

Not built (needs things Hop doesn't have): a system webcam for Zoom/FaceTime (paid Apple developer account for a
camera extension), switching the hotspot on by itself (Android forbids it), phone→Mac images without the tile
(Android blocks background clipboard reads).

## Mixed versions
- New Mac + old phone app (or the reverse): the link still connects (v1) until the first v2 connection. After that,
  an old app on either side is refused for that pairing. Re-pair to undo.
- The phone window over Wi-Fi needs both apps updated (the Mac no longer falls back to unencrypted adb on normal Wi-Fi).

## Builds on GitHub only (no developer tools on the Mac)
- **Build Mac** / **Build Android** workflows run on pushes that touch each app (Apple silicon only for dev builds,
  half the time), keep the file on the run's page, and refresh a rolling **dev-build** pre-release from `main`.
- **Release** runs from the Actions page with a version number: bumps both apps, tags, builds universal + signed, publishes.
- **adb bundled in Hop.app** (`Contents/Helpers/adb`, from the build machine's Android SDK). Hop prefers it, clears
  its download quarantine flag on first use, and falls back to an installed adb. The Mac needs nothing but Hop.app.
- `mac/build.sh`: `ARCHS=arm64` for a single-architecture build, `BUNDLE_ADB=1` to require adb.
- `CLAUDE.md` tells Claude Code how to build and fix through Actions and which design rules to keep.

## Phone camera window: upright picture, switch in place
- The picture now stands upright however you hold the phone: while the window is open the phone reports how it's
  held (motion sensor, off otherwise) and the Mac turns the picture; saved photos are turned too. The front camera is
  mirrored like a selfie preview (photos aren't).
- Switch Camera keeps the window: the last picture blurs while the other camera connects, then the new one fades in.
- Continuity Camera: the phone waits for the Mac's request if the capture screen opens first (it used to close
  silently, so nothing seemed to happen).

## Not verified here
Neither app could be compiled in the environment where these changes were written (no Xcode or Android SDK); expect a
few small compile fixes. All source files pass a bracket-balance check. The
key exchange was tested for interoperability: a Java port of the phone code against a CryptoKit-equivalent Mac side,
25 handshakes, with invalid public keys rejected. The bundled server download and checksum check were tested. Please
build and run through this checklist:

1. Push to GitHub and let **Build Mac** and **Build Android** run; fix any compile errors (see `CLAUDE.md`). Install
   `Hop-mac.zip` and `Hop-android.apk` from the **dev-build** pre-release.
2. Pair, then check the Hop link connects. On the Mac, `defaults read com.phonemod.hop | grep requireV2` should list
   your pairing after the first connection.
3. Plug in USB, press ⌘M, and check the phone window appears (this tests the scrcpy 5.1 stream format).
4. Still on USB: the phone may ask "Allow wireless debugging on this network?". Allow it. Unplug and press ⌘M again:
   it should open over Wi-Fi. `adb devices` should show `<phone-ip>:<port>` (not `:5555`).
5. Restart the phone, wait for Hop to reconnect, press ⌘M without a cable: the window should still open.
6. Sleep the Mac for a few minutes, wake it: the phone should reconnect within about 15 seconds.
7. Copy text on the phone: it should arrive on the Mac (clipboard over Wireless debugging).

New features:

8. Allow Photos on the phone, take a screenshot: it should appear in the Mac's Downloads within a few seconds.
   Open Hop's menu → Recent Photos on Phone → click one.
9. Copy an image on the Mac (⌃⇧⌘4 then drag, or Copy Image in Safari), paste in a phone chat. Copy an image on the
   phone, tap the tile, paste on the Mac.
10. Hop menu → Phone Camera; press Space (Take Photo), then Switch Camera.
11. Show the phone screen, Record Phone Screen, do something, Stop: the MP4 in Movies should play in QuickTime.
12. Play music on the phone: the menu shows it; Pause / Next work. Try Media Keys Control Phone with the play key.
13. ⌘K (Type on Phone), type into a phone text field.
14. Allow "Send texts from Mac", send yourself a text from the Mac.
15. Toggle Phone Do Not Disturb; tap Ring my Mac on the phone.
16. Turn on Lock Mac When Phone Leaves, walk away with the phone: the Mac locks about 5 seconds after "away".
17. Ask Phone for Hotspot: the phone shows a notification that opens hotspot settings.
18. Banners: on your monitor, check they appear top-right in Light and Dark mode; swipe one away; reply to a phone
    notification from its banner.
19. Continuity Camera: in TextEdit (rich text), right-click → Services → Take Photo with Phone (if it's missing, enable
    it in System Settings → Keyboard → Keyboard Shortcuts → Services). Try Scan Document (multi-page → PDF) and Add Sketch.
20. Camera → Use Phone as Webcam (USB), then pick it in FaceTime. Stop it from the menu or by unplugging.
21. Open a page in Chrome on the phone (with a debugging connection up): the Safari icon appears in the menu bar.
    In Safari on the Mac, Hop menu → Continue on Phone.
22. Messages: pair once with the QR code; close and reopen (should go straight to your chats).
23. Phone → Play Phone Audio on Mac, play music on the phone. Open the phone window over Wi-Fi: sound should play.
24. Start Google Maps navigation or a timer on the phone: it appears in the menu bar and disappears when it ends.
25. Plug in by USB once: Settings shows "Hop helper running". Unplug, copy text and an image on the phone: both reach
    the Mac. Phone → Turn On Hotspot with the Mac off Wi-Fi: the hotspot comes on and the Mac joins it.
