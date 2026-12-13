# Hop: notes for Claude Code

Hop is an Android ↔ Mac continuity app (fork of Mr-vero/hop 1.1.0, MIT). The Mac side is a menu-bar agent written as a
Swift package (`mac/`); the phone side is a Kotlin + Jetpack Compose app (`android/`). The two talk over Hop's own
encrypted link (see `PROTOCOL.md`), and the phone-screen features also use adb with scrcpy's on-phone server.
`CHANGES.md` lists everything this fork added and the test checklist.

## How builds work here: GitHub Actions only

The owner keeps his Mac free of developer tools: no Xcode, no Android Studio, no Homebrew, no adb installed. **Never
tell him to install them or to run build commands on his Mac.** Everything is compiled by GitHub Actions:

| Workflow | Runs when | Produces |
|---|---|---|
| `Build Mac` (`build-mac.yml`) | a push touches `mac/**` | `Hop-mac.zip` (Apple silicon, adb bundled) |
| `Build Android` (`build-android.yml`) | a push touches `android/**` | `Hop-android.apk` (signed with Hop's key) |
| `Release` (`release.yml`) | started by hand with a version | bumps versions, tags, universal Mac build, GitHub release |

Pushes to `main` also refresh the `dev-build` pre-release, which is where the owner downloads the latest builds.

Your own sandbox is Linux, so it can't build the Mac app; treat Actions as the compiler for both sides. The loop:

1. Make the change, commit and push (to the branch you're working on).
2. Find the run: `gh run list --branch <branch> --limit 4`
3. Wait for it: `gh run watch <run-id> --exit-status`
4. If it failed: `gh run view <run-id> --log-failed`, fix, push again.

If `gh` isn't available or authenticated, ask the owner to paste the failing log from the Actions page.

macOS runner minutes are expensive (10× Linux), so batch fixes: read the whole error log and fix every error you can
see before pushing again, rather than one error per run.

## Rules for fixing compile errors

- Fix the error, nothing more. Don't change behaviour, protocol messages, UI text or layout while doing so.
- Keep both sides of the link in step: anything in `Wire.swift` / `Server.swift` must match `Wire.kt` / `HopLink.kt`
  byte for byte (handshake labels, field names, key derivation order). The v2 handshake was interop-tested.
- Don't touch the scrcpy pin in `mac/build.sh` (version and SHA-256) unless asked.
- Don't commit signing material. The APK key lives only in the repository secrets `ANDROID_KEYSTORE_BASE64` and
  `ANDROID_KEYSTORE_PASSWORD` (alias `hop`, CN=Hop).
- Swift: `@MainActor` classes are common; prefer small fixes (`Task { @MainActor in … }`, `nonisolated`, explicit
  types) over restructuring.

## Design rules (from the owner)

- macOS-native look: system menus, `NSVisualEffectView`, SF Symbols, semantic colours. No custom chrome.
- No notch design. All on-screen UI is banners at the top-right, where macOS notifications appear (`ConnectHUD.swift`,
  `BannerCards.swift`). He uses external monitors.
- Economical: nothing polls while idle; background checks only reuse connections that are already up and never wake
  the phone; windows free their resources when closed.
- No calls on the Mac (he doesn't want them). Quick Share / AirDrop is handled by the Pixel itself, not Hop.
- Short, plain UI text.

## Map

```
mac/Sources/Hop/   AppDelegate (menu, wiring) · Server/Wire (link + crypto) · Mirror/PhoneStream (scrcpy, adb)
                   ConnectHUD/BannerCards (banners) · Continuity, ContinuityCamera, Handoff, Capture, MacExtras …
mac/build.sh       builds Hop.app; bundles scrcpy-server (pinned) and adb (Contents/Helpers/adb)
android/app/src/main/java/com/phonemod/hop/
                   HopLink/Wire (link + crypto) · Inbox (messages from the Mac) · Features, Photos, Capture, Helper …
                   helper/HopHelper.kt: runs as the shell user via app_process (started by the Mac over adb)
```
