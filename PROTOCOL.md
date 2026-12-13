# Hop protocol (v2)

Galaxy phone <-> Mac over the local network. No cloud, no accounts.

## Pairing
The Mac generates a random 32-byte pairing key once and shows it as a QR code:

    hop1|<base64 key>|<bonjour service name>|<mac ip>|<port>|<mac name>

The phone scans it and stores the key. Possessing the key is what proves a device is paired.

## Discovery
The Mac advertises Bonjour service `_hop._tcp` named `Hop-<id>` on TCP port 47900 (or any free port).
The phone finds it with NsdManager, falling back to the ip/port from the QR code.

## Framing
Every frame is `[u32 big-endian length][payload]`, payload at most 1 MiB.

## Handshake
v2 (forward secrecy, Hop 1.2+):
1. phone -> mac, plaintext JSON: `{"t":"hi","v":2,"r":"<base64 32 random bytes>","e":"<base64 phoneE>"}`
2. mac -> phone, plaintext JSON: `{"t":"hi","v":2,"r":"<base64 32 random bytes>","e":"<base64 macE>"}`
3. `phoneE`/`macE` are one-off P-256 public keys, 65-byte uncompressed points (`04 || X || Y`, CryptoKit's
   `x963Representation`). Both sides reject points that aren't on the curve. `shared` = the 32-byte ECDH X coordinate.
4. Both derive `session = HMAC-SHA256(pairingKey, "hop-v2" || phoneR || macR || phoneE || macE || shared)`.

The ephemeral private keys are discarded after the handshake, so a pairing key stolen later can't decrypt recorded
sessions. The pairing key still keys the HMAC, so only the paired devices arrive at the same session key.

v1 (Hop 1.1 and older): no `"e"`, and `session = HMAC-SHA256(pairingKey, "hop-v1" || phoneR || macR)`.
A v1 peer ignores `"e"` and answers v1, so mixed versions still connect. Once a pairing has completed a v2 handshake,
both sides refuse v1 for that pairing (stripping `"e"` from the plaintext hello would otherwise force a downgrade).
Re-pairing clears this.

From then on each payload is `nonce(12) || AES-256-GCM(session, plaintext) || tag(16)`.
Nonce = 4-byte sender prefix (phone 1, mac 2) + 8-byte big-endian counter starting at 0.
Receivers require the counter to increase by exactly one, so frames can't be replayed or reordered.

The first encrypted frame from each side is `{"t":"hello","name":"..."}`; failing to decrypt it ends the connection.

## Messages (encrypted plaintext = type byte + body)
Type 0 = UTF-8 JSON:
- `{"t":"hello","name":"Galaxy S25 Ultra"}`
- `{"t":"otp","code":"482913","from":"BCA"}` (phone -> mac only)
- `{"t":"text","text":"https://..."}` (either way; links open, other text is copied)
- `{"t":"file","name":"a.jpg","size":123,"mime":"image/jpeg"}`, followed by type-1 frames
- `{"t":"ping"}` / `{"t":"pong"}`

Type 1 = raw file bytes for the file announced most recently, sent until `size` bytes have arrived.
A sender never interleaves other frames inside a file transfer.

### Added in 1.1 (all type 0, over the same encrypted link)
Phone -> Mac:
- `{"t":"near","near":true|false|null,"rssi":-42}`: the phone's own verdict from the Mac's Bluetooth signal (null: it hasn't heard the Mac lately, so the Mac measures for itself).
- `{"t":"near-calibrated","ok":true,"rssi":-40}`: reply to `near-calibrate`.
- `{"t":"status","battery":82,"charging":true,"signal":3}`: on connect and when it changes.
- `{"t":"notif","id":"<key>","app":"WhatsApp","pkg":"com.whatsapp","title":"…","text":"…","reply":true,"icon":"<base64 PNG 64px>"}` and `{"t":"notif-gone","id":"<key>"}`.
- `{"t":"call","state":"ringing"|"active"|"ended","id":"<key>","name":"…","detail":"…"}` (only from the default dialer).

### Added in 1.2 (type 0)
Phone -> Mac:
- `{"t":"adb","port":37099,"hotspot":false}`: where Android's encrypted Wireless debugging listens (port 0: off or
  unknown), and whether the Mac is on the phone's own hotspot (Wireless debugging can't run there). Sent on connect
  and in reply to `adb-wifi`.

Mac -> phone:
- `{"t":"adb-wifi","enable":true|false}`: report the above; with `enable`, first switch Wireless debugging on if it's
  off (only if USB debugging is on and the Mac granted Hop WRITE_SECURE_SETTINGS over USB). The Mac only connects to
  the port at the address of this encrypted link. The legacy unencrypted `adb tcpip 5555` is used only on the phone's
  own hotspot, or if the user opts in on the Mac (`defaults write com.phonemod.hop allowLegacyWireless -bool true`).

### Added for the new features (type 0 unless noted)
Phone -> Mac:
- `{"t":"media","active":true,"app":"Spotify","pkg":"…","title":"…","artist":"…","playing":true}` or `{"t":"media","active":false}`:
  what's playing (from the media sessions the notification listener can see). Sent on connect and on changes.
- `{"t":"dnd-state","on":true}`: the phone's Do Not Disturb. Sent on connect and on changes.
- `{"t":"photos","items":[{"id":123,"name":"PXL_….jpg","thumb":"<base64 JPEG ≤144px>"}]}`: the 12 latest photos.
  Sent on connect and a couple of seconds after new images appear.
- `{"t":"sms-sent","ok":true,"to":"+974…","why":""}`: result of `sms-send`.
- `{"t":"ring-mac"}`: Find My Mac.
- File announcements may carry `"kind":"screenshot"` (sent by itself after a screenshot) or `"kind":"photo"` (asked
  for with `photo-get`), and `"clip":true` (an image copied on the phone: the Mac puts it on its clipboard).

Mac -> phone:
- `{"t":"media-cmd","cmd":"toggle"|"play"|"pause"|"next"|"prev"}`
- `{"t":"dnd","on":true|false}` (requested through the notification listener's interruption filter)
- `{"t":"sms-send","to":"+974…","text":"…"}` (only if the user allowed "Send texts from Mac")
- `{"t":"photo-get","id":123}`, `{"t":"photos-refresh"}`
- File announcements may carry `"clip":true`: an image copied on the Mac, which the phone puts on its clipboard
  (through a private FileProvider URI) instead of saving it.

Bluetooth: to ask for the hotspot, the Mac advertises for 60 s with its local name made from the label `"hop-mac-hs"`
instead of `"hop-mac"`. The phone still treats it as the Mac's signal, and shows a notification that opens its hotspot
settings (Android doesn't let apps switch the hotspot on).

Over the scrcpy control socket the Mac also sends `RESET_VIDEO` (type 17) when a recording starts, for an immediate
keyframe. The phone camera window uses scrcpy's `video_source=camera`.

### Continuity (type 0)
Phone -> Mac:
- `{"t":"live","key":"…","app":"Maps","title":"…","text":"…","progress":0.4|-1,"category":"navigation","chrono":false,"countdown":false,"when":<ms>}`,
  `{"t":"live-end","key":"…"}`: Live Activities (ongoing notifications with progress, a clock, or a live category).
- `{"t":"capture-cancel","req":"…"}`; captures arrive as files with `"kind":"capture","req":"…"`.
- `{"t":"phone-clip","text":"…"}`: text copied on the phone (from the Hop helper or Share → Copy to Mac); images come as
  files with `"clip":true` (plus `"auto":true` from the helper, ignored while Universal Clipboard is off).

Mac -> phone:
- `{"t":"live-open","key":"…"}`
- `{"t":"capture-req","req":"…","kind":"photo|scan|sketch|markup"}` announces a capture; the Mac then starts
  `com.phonemod.hop/.CaptureActivity --es req … --es kind …` over adb, or sends `{"t":"capture-notify","req":"…"}`.
  The activity refuses any request not announced in the last 5 minutes. Markup sends the image first as a file with
  `"kind":"markup-src","req":"…"`.

Hop helper (on the phone, started by the Mac over adb as `app_process … com.phonemod.hop.helper.HopHelper <folder>`,
running as the shell user): reads one-line commands (`hotspot-on`, `hotspot-off`, `ping`) from
`<Hop external files>/helper/cmd`, and answers with `am broadcast -n com.phonemod.hop/.HelperReceiver --es event
ack|hello|hotspot|clip-text|clip-image …`. The receiver requires `android.permission.DUMP`, which the shell holds and
apps can't. Tethering uses `TetheringManager.startTethering(TetheringRequest(TETHERING_WIFI), …)` as `com.android.shell`.

### 1.1
Mac -> phone:
- `{"t":"clip","text":"…"}`: universal clipboard (concealed/transient copies are never sent).
- `{"t":"notif-reply","id":"<key>","text":"…"}`, `{"t":"notif-dismiss","id":"<key>"}`, `{"t":"notif-open","id":"<key>"}`.
- `{"t":"call-answer"}`, `{"t":"call-decline"}`, `{"t":"ring"}`, `{"t":"ring-stop"}`, `{"t":"near-calibrate"}`.

## Near-Mac Bluetooth signals
Tokens are `HMAC-SHA256(pairingKey, label || window_u64be [|| flag_u8])`, truncated, with `window = unix_time / 300`; receivers accept the current window ±1.
- Mac advertises service `6B0F1E53-8D3A-4C7B-9E21-5A4F3C2D1B0E` with local name `"H" + hex(token("hop-mac"))[0..6]`. The phone requires the full name.
- Phone advertises (non-connectable, no service ID, no name) manufacturer data `0xFFFF` + `token("hop-near", flag)[0..6]`, flag 1 near, 2 away, absent when it isn't judging. The Mac only uses the flag to close the phone window; opening requires the `near` link message.

### Phone camera window orientation
- Mac → phone `{"t":"cam-orient","on":true,"facing":"back"|"front"}` while the Mac's phone camera window is open
  (sent again after switching cameras), and `{"t":"cam-orient","on":false}` when it closes.
- Phone → Mac `{"t":"cam-rotation","deg":0|90|180|270,"mirror":bool}`: the clockwise turn the raw camera picture
  needs to stand upright (worked out like `CaptureRequest.JPEG_ORIENTATION` from the sensor orientation and how the
  phone is held), sent at start and whenever it changes. `mirror` is true for the front camera (preview only).
