# Hop 1.2 (proposed): security and robustness

Built on Hop 1.1.0. Update **both** apps together (see "Mixed versions" below).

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

## Mixed versions
- New Mac + old phone app (or the reverse): the link still connects (v1) until the first v2 connection. After that,
  an old app on either side is refused for that pairing. Re-pair to undo.
- The phone window over Wi-Fi needs both apps updated (the Mac no longer falls back to unencrypted adb on normal Wi-Fi).

## Not verified here
Neither app could be compiled in the environment where these changes were written (no Xcode or Android SDK). The
key exchange was tested for interoperability: a Java port of the phone code against a CryptoKit-equivalent Mac side,
25 handshakes, with invalid public keys rejected. The bundled server download and checksum check were tested. Please
build and run through this checklist:

1. `cd mac && ./build.sh` and `cd android && ./gradlew installDebug`; fix any compile errors.
2. Pair, then check the Hop link connects. On the Mac, `defaults read com.phonemod.hop | grep requireV2` should list
   your pairing after the first connection.
3. Plug in USB, press ⌘M, and check the phone window appears (this tests the scrcpy 5.1 stream format).
4. Still on USB: the phone may ask "Allow wireless debugging on this network?". Allow it. Unplug and press ⌘M again:
   it should open over Wi-Fi. `adb devices` should show `<phone-ip>:<port>` (not `:5555`).
5. Restart the phone, wait for Hop to reconnect, press ⌘M without a cable: the window should still open.
6. Sleep the Mac for a few minutes, wake it: the phone should reconnect within about 15 seconds.
7. Copy text on the phone: it should arrive on the Mac (clipboard over Wireless debugging).
