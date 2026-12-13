<p align="center">
  <img src="art/icon-1024.png" width="140" alt="Hop icon">
</p>

<h1 align="center">Hop</h1>

<p align="center">
  <b>The Continuity your Android phone never had.</b><br>
  Bring your Android phone near your Mac and it appears on screen. Notifications and calls as banners on your Mac, one shared clipboard, files and codes.<br>
  It connects directly over your Wi-Fi, hotspot or cable, and its link is encrypted end to end. No cloud, no account, no tracking.
</p>

<p align="center">
  <a href="../../releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/Mr-vero/hop?label=download&color=4a66ff"></a>
  <img alt="Android 12+" src="https://img.shields.io/badge/Android-12%2B-3ddc84">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111">
  <a href="LICENSE"><img alt="MIT" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

<p align="center"><a href="https://mr-vero.github.io/hop/"><b>mr-vero.github.io/hop</b></a></p>

---

iPhone owners get AirDrop, auto-filled SMS codes and iPhone Mirroring for free. Hop gives an Android phone the same tricks with a Mac. It's two small apps: a menu-bar app on the Mac and a companion app on the phone.

## What it does

| | |
|---|---|
| 📱 **Bring it near, it's on your Mac** | Set the phone beside your Mac and it springs onto the screen in a slim phone window (with a hover toolbar: close, back, home, recents). Walk away and it tucks away again. The phone's own screen goes dark while you use it, like iPhone Mirroring. |
| 🔔 **Notifications on your Mac** | Phone notifications slide in at the top-right, like macOS banners, with the app's icon. **Reply** from the Mac, **dismiss** them, or **click** one to open that chat on the phone, right inside the phone window. |
| 📞 **Calls** | An incoming call shows the caller in a banner with **Answer** and **Decline**. You still talk on the phone. |
| 📋 **One clipboard** | Copy on one device, paste on the other. Passwords (copies password managers mark private) are never synced. |
| 🔑 **Codes, instantly** | A verification code arrives by text and it's **already on your Mac's clipboard**. Press ⌘V. It clears itself after 2 minutes. |
| 🖥 **Dock mode** | ⌘D opens a full Android desktop (taskbar, app windows) in a resizable Mac window that can go full screen. Your phone stays free to use. |
| 📁 **Files, both ways** | Drop files onto the phone window or the menu-bar icon, or share from the phone with **Send to Mac**. Links open in your Mac's browser. |
| 🔋 **At a glance** | Battery, charging and signal in Hop's menu, plus recent codes and **Find My Phone**, which rings it at full volume even on silent. **Ring my Mac** on the phone does the reverse. |
| 📸 **Screenshots & photos** | Take a screenshot on the phone and it lands in the Mac's Downloads. **Recent Photos on Phone** in Hop's menu shows the latest photos: click one to get it. |
| 🖼 **Images on the clipboard** | Copy an image on the Mac and paste it on the phone. The other way: copy it on the phone and tap the Quick Settings tile. |
| 📷 **Continuity Camera** | Right-click in Notes, Pages, Mail or TextEdit → **Services → Take Photo / Scan Document / Add Sketch with Phone**: the camera, Google's document scanner or a drawing canvas opens on the phone by itself, and the result lands at your cursor. **Mark Up Image on Phone** annotates a selected image. Also in Hop's **Camera** menu (result on the clipboard). |
| 🎥 **Phone as webcam** | **Camera → Use Phone as Webcam (USB)** turns the phone into a real camera for FaceTime, Zoom and Teams (Android 14+ webcam mode). **Phone Camera Window** shows the camera in a window, with Take Photo. |
| 🧭 **Handoff** | Reading a page in Chrome on the phone? A Safari icon appears in the menu bar: click to continue on the Mac. **Continue on Phone** sends the page open in Safari, Chrome, Arc, Edge or Brave to the phone. |
| 💬 **Messages** | **Messages** opens your conversations (SMS, MMS and RCS) in a Mac window, using Google Messages for Web. Pair once with its QR code. |
| 🔊 **Phone audio on Mac** | **Phone → Play Phone Audio on Mac** plays the phone's sound through the Mac, like AirPlay to Mac. The phone window has sound over Wi-Fi too now. |
| 🚗 **Live Activities** | Navigation, deliveries and rides, downloads, timers and workouts on the phone appear in the Mac's menu bar while they're running. |
| ⏺ **Record the screen** | **Record Phone Screen** saves an MP4 of the phone window to Movies, without re-encoding. |
| 🎵 **Now playing** | What's playing on the phone shows in Hop's menu with play/pause and skip. Optionally the Mac's media keys control it. |
| ⌨️ **Type on the phone** | **Type on Phone…** (⌘K) sends your Mac keyboard to the phone without opening its window. |
| ✉️ **Texts and quiet** | **Send Text Message…** sends a new SMS from the phone. **Phone Do Not Disturb** switches it from the Mac. |
| 🔒 **Lock when you leave** | **Lock Mac When Phone Leaves** locks the Mac a few seconds after you walk away with your phone. |
| 📶 **Hotspot** | **Phone → Turn On Hotspot**: with the Hop helper running, the phone's hotspot just comes on and the Mac joins it; otherwise one tap on the phone's notification. |
| 🛠 **Hop helper** | A tiny background program the Mac starts on the phone over USB or wireless debugging (as scrcpy and Shizuku do). It makes the hotspot zero-tap and sends what you copy on the phone (text and images) to the Mac by itself. It runs until the phone restarts; the Mac restarts it when it can. |

## How it works

```
 Android phone                                   Mac
┌──────────────┐   Bonjour (_hop._tcp) + QR    ┌──────────────┐
│  Hop app     │ ───────────────────────────►  │  Hop.app     │
│  SMS codes   │   TCP, AES-256-GCM per        │  menu bar    │
│  share sheet │   session, same Wi-Fi only    │  clipboard   │
│  QS tile     │ ◄───────────────────────────► │  Downloads   │
└──────────────┘                               └──────┬───────┘
        ▲            adb + scrcpy server              │
        └─────────── (USB or wireless debugging) ─────┘
                       phone screen mirroring
```

- **Pairing:** pair once by scanning a QR code. It carries a random 32-byte key that never leaves your two devices.
- **Encryption:** each connection does a one-off P-256 key exchange and derives a fresh session key from it and the pairing key (HMAC-SHA256), then encrypts every frame with AES-256-GCM. Because the exchange keys are thrown away, a pairing key stolen later can't decrypt traffic recorded earlier (forward secrecy). Frame counters stop anything being replayed or reordered. The full spec is in [PROTOCOL.md](PROTOCOL.md).
- **Waking up:** when the Mac wakes from sleep it restarts its listener and Bluetooth signal, and a phone that hears the Mac while disconnected reconnects at once instead of waiting out its retry delay.
- **Near or away:** the Mac sends a small Bluetooth signal named with a token from the pairing key that changes every 5 minutes. The phone measures its strength, decides "near" or "away" itself, and tells the Mac over the encrypted link (a backup copy rides in the phone's own signed signal, which can only ever *close* the window). Fine-tune the distance with **Calibrate Distance…**.
- **Battery:** the phone listens for the Mac in short bursts, and continuously only while the Mac is in range. The link idles with a ping every two minutes. A quiet notification keeps Hop from being put to sleep.
- **Mirroring:** a direct client for the [scrcpy](https://github.com/Genymobile/scrcpy) server, a pinned copy of which ships inside Hop.app (both the 3.x and the 4.x+ stream formats are understood). It decodes the H.264 stream with VideoToolbox and plays raw PCM audio. Without a cable it uses Android's encrypted **Wireless debugging**.

## Install

Download both from the **[latest release](../../releases/latest)**.

### Mac (macOS 14 Sonoma or later; Apple silicon or Intel)
1. Unzip `Hop-mac.zip` and drag **Hop.app** to **Applications**.
2. Hop isn't notarized yet, so the first time, **right-click → Open → Open**. If macOS says the app is damaged, run this in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Hop.app
   ```
3. When asked, allow **Local Network** and **Notifications**.

### Android (Android 12 or later)
1. Download `Hop-android.apk` on the phone and install it. You'll need to allow installs from your browser or file manager.
2. Open Hop → **Pair with Mac**, then on the Mac choose **Hop menu → Pair Phone…** and scan the code.
3. Under **Set up**, turn on:
   - **Codes & notifications to Mac:** shows notifications on the Mac and catches codes from apps. If Android says it's a **restricted setting**, open **Settings → Apps → Hop → ⋮ → Allow restricted settings** first. A switch lets you keep notifications off if you only want codes.
   - **Codes from SMS:** Android 15+ hides codes inside notifications from other apps, so Hop reads incoming texts instead. It looks only for the code, and only the code is sent.
   - **Near your Mac:** the private Bluetooth signal (Android calls it "Nearby devices").
   - **Calls on Mac**, **Alerts from Mac** and the **Quick Settings tile** are optional.
   - **Screenshots & photos to Mac** (Photos permission) and **Send texts from Mac** (SMS permission) are optional. If you
     pick "Select photos" for Photos access, only the photos you chose can be seen.
4. On the Mac, turn on **Show Phone When It's Near** in Hop's menu and allow **Bluetooth** when asked.

> **"Harmful app blocked"?** Google Play Protect warns about any app from outside the Play Store that reads SMS and notifications, because code-stealing malware does the same. Hop's full source is in this repo, so you can check exactly what it does. Tap **More details → Install anyway**.
>
> In some countries Google blocks these installs with no override. Install over USB from your Mac instead: turn on **USB debugging**, plug in, and run `adb install Hop-android.apk` (Hop's own copy is at `/Applications/Hop.app/Contents/Helpers/adb`).

### Phone on your Mac and dock mode
These use Android's debugging bridge, so they need a one-time setup:
1. Nothing to install on the Mac: Hop.app brings its own adb and scrcpy's phone-side server. (A Hop.app you built
   yourself without adb uses an installed one, e.g. `brew install android-platform-tools`.)
2. On the phone, turn on **Developer options → USB debugging**. Plug the phone into the Mac and tick **Always allow from this computer**.
3. Choose **Show Phone Screen** (⌘M). While the cable is in, Hop turns on Android's encrypted **Wireless debugging** and lets Hop on the phone switch it back on later. After that it works over Wi-Fi without the cable, even after the phone restarts or joins another Wi-Fi (while Hop on the phone is connected). The first time on each Wi-Fi network, the phone asks **"Allow wireless debugging on this network?"**: tap **Always allow**.
4. On your phone's own hotspot, Wireless debugging can't run, so Hop uses the older unencrypted mode there instead. That link is private to your two devices; set it up with the cable while the Mac is on the hotspot.

| In the phone window | |
|---|---|
| Click / drag / scroll | Touch, swipe, scroll |
| Right-click | Back |
| Middle-click | Home |
| ⌘H · ⌘B · ⌘S | Home · Back · Recent apps |
| ⌘N | Pull down notifications |
| ⌘V | Paste the Mac clipboard into the phone |
| ⌘O | Turn the phone's own screen on or off |
| ⌘+ / ⌘− | Bigger / smaller window |
| ⌘W | Close (locks the phone) |
| Hover over the phone | Toolbar: close, back, home, recents |
| Drop files on it | Sends them to the phone's Downloads/Hop |

## Build from source

### On GitHub (nothing to install)
Push to your fork and GitHub Actions builds both apps (`.github/workflows/`):
- **Build Mac** and **Build Android** run when a push touches `mac/` or `android/`. Each run keeps its file on the
  run's page, and pushes to `main` refresh the **dev-build** pre-release with `Hop-mac.zip` and `Hop-android.apk`.
- **Release** (Actions → Release → Run workflow, type `1.3.0`) bumps both versions, tags, builds a universal Hop.app and
  the signed APK, and publishes the release.
- The APK is signed when the repository secrets `ANDROID_KEYSTORE_BASE64` (the keystore, base64) and
  `ANDROID_KEYSTORE_PASSWORD` exist (key alias `hop`, CN=Hop). Keep the same key, or updates won't install over the app.

Hop.app from these builds includes adb, so the Mac needs nothing else installed. Hop.app is ad-hoc signed: the first
time, macOS blocks it. Open **System Settings → Privacy & Security** and click **Open Anyway** (or run
`xattr -dr com.apple.quarantine /Applications/Hop.app` once).

### On a Mac with developer tools
**Mac:** requires Xcode 16 or later (or its command-line tools). The first build downloads the pinned scrcpy-server from scrcpy's GitHub release and checks its SHA-256. If an adb is installed (Android SDK or Homebrew), it is bundled too.
```bash
cd mac
./build.sh                # universal, ad-hoc signed build/Hop.app
ARCHS=arm64 ./build.sh    # Apple silicon only, faster
open build/Hop.app
```

**Android:** requires JDK 17+ and the Android SDK (platform 36).
```bash
cd android
./gradlew installDebug       # onto a connected phone
./gradlew assembleRelease    # signed only if keystore.properties exists
```
For signed release builds, create `android/keystore.properties` with the four keys `storeFile`, `storePassword`, `keyAlias` and `keyPassword`. Never commit it. `./release.sh 1.0.2` does a full release from a Mac with Xcode, the Android SDK and a logged-in `gh`.

### Project layout
```
mac/        Swift package: menu-bar app, link server, near sensor, banners, clipboard sync, phone window
android/    Kotlin + Jetpack Compose app: link, near signals, notifications/calls bridge, codes, share targets
art/        Icon source (SVG)
PROTOCOL.md Wire protocol
```

## Privacy

- Nothing touches a server. Hop has no analytics, no crash reporting, no accounts and no cloud relay.
- Bluetooth signals are signed with the pairing key and change identity every 5 minutes, so they can't be used to follow you, and they carry no personal data. A replayed signal alone can't open the phone window: that takes the paired phone connected over the encrypted link, and an unlocked Mac.
- Codes, notifications, replies, calls, clipboard text and files all travel over the AES-256-GCM link. The phone window and dock mode use Android's debugging connection instead: over USB, or Android's TLS-encrypted Wireless debugging over Wi-Fi. The old unencrypted wireless mode is used only on your phone's own hotspot, unless you opt in with `defaults write com.phonemod.hop allowLegacyWireless -bool true`.
- Notifications marked secret never leave the phone; private ones show only their lock-screen version. Hop's banners are hidden from screen sharing and recordings.
- Only the phone's real dialer can show a call. Phone clipboard changes are announced on the Mac and marked so clipboard managers don't keep them.
- The phone window and clipboard use wireless debugging only at the address the encrypted link vouches for; otherwise only the USB cable. Hop only switches Wireless debugging on when your paired Mac asks over the encrypted link, and never if you've turned USB debugging off.
- From texts and notifications, **only the extracted code** (plus the sender's name) is sent, and only to your paired Mac.
- Screenshots are sent only while "Send new screenshots" is on; photos only when you click one on the Mac. Images copied on the Mac live in Hop's private cache and reach other apps only when you paste.
- Texts are sent only when you press Send on the Mac, and only after you've allowed "Send texts from Mac" on the phone.
- Shares always ask before sending, so another app can't quietly push links or files to your Mac. Hop never sends its own private files.
- Files received on the Mac get macOS's download quarantine, so Gatekeeper checks anything runnable before it opens.
- OTPs are marked as concealed on the Mac clipboard, so clipboard managers don't keep them. They also clear after 2 minutes.
- Received files stay in `~/Downloads` on the Mac and `Downloads/Hop` on the phone.
- Unpair anytime from **Pair Phone… → Unpair & Make New Code** on the Mac. The old key stops working immediately.

## Limitations

- Both devices must be on the same Wi-Fi (or the Mac on the phone's hotspot). Many guest and hotel networks block devices from seeing each other.
- Codes that only appear inside app notifications are hidden by Android 15+ unless they also come by SMS.
- The phone window needs USB debugging and one cable connection to set up. Wireless debugging needs Android 11+ (Hop needs 12+ anyway) and Wi-Fi; Android asks once per network.
- Bluetooth distance is approximate; use **Calibrate Distance…** to suit your desk. That matters most for **Lock Mac When Phone Leaves**.
- The phone camera window isn't a system camera for Zoom or FaceTime: that needs a macOS camera extension, which needs a paid Apple developer account to sign. It needs Android 12+.
- Screen recordings are video only, and end if the phone rotates (an MP4 can't change size midway).
- **Ask Phone for Hotspot** can't switch the hotspot on by itself (Android doesn't allow apps to); it needs **Near your Mac** on the phone.
- Without the Hop helper, images copied on the phone reach the Mac through the tile or Share → Copy to Mac (Android doesn't let apps read the clipboard in the background). Android shows a small "pasted from your clipboard" note when the helper reads a copy.
- The helper stops when the phone restarts; it starts again the next time the Mac has a debugging connection (USB, or wireless debugging).
- Messages uses Google Messages for Web, which relays through Google's servers; everything else in Hop stays on your local network.
- Handoff works with Chrome and other Chromium browsers on the phone, while a debugging connection is up. Continue on Phone asks once for permission to read your browser's page (Automation).
- Webcam mode needs the USB cable and a phone that offers Android's webcam mode (Pixel 6 and newer on Android 14+, and others).
- **Media Keys Control Phone** sends the Mac's play/pause keys to the phone while it's playing, so turn it off if you also play music on the Mac.
- The phone window's corner shape is matched to Galaxy and Pixel phones (by model name); others get the Galaxy look.

## Credits

Screen mirroring uses the on-phone server from [scrcpy](https://github.com/Genymobile/scrcpy) by Genymobile (Apache 2.0). An unmodified copy of `scrcpy-server` is bundled in Hop.app with its licence (`Contents/Resources/scrcpy-LICENSE.txt`).

## License

[MIT](LICENSE)
