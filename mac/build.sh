#!/bin/sh
# Builds Hop.app into build/, ad-hoc signed. Universal (Apple silicon + Intel) unless ARCHS says otherwise:
#   ARCHS=arm64 ./build.sh        Apple silicon only (about half the build time; what the dev builds use)
#   BUNDLE_ADB=1 ./build.sh       fail if no adb can be found to bundle (the GitHub Actions builds set this)
set -e
cd "$(dirname "$0")"

# scrcpy's on-phone server, bundled so a scrcpy update can't change the protocol under Hop. Pinned to one release
# and checked against the SHA-256 that scrcpy publishes (doc/build.md in its repository). To move to a newer one,
# change both lines and check that the phone window still works.
SCRCPY_VERSION=5.1
SCRCPY_SHA256=7adb82c9634e015df3b34d7eef44a2a0fde4cd2a5d302a886e438e47f15c1739
SERVER="vendor/scrcpy-server-v$SCRCPY_VERSION"
verify() { echo "$SCRCPY_SHA256  $1" | shasum -a 256 -c - >/dev/null 2>&1; }
if ! [ -f "$SERVER" ] || ! verify "$SERVER"; then
  mkdir -p vendor
  echo "Downloading scrcpy-server v$SCRCPY_VERSION"
  curl -fsSL -o "$SERVER.part" "https://github.com/Genymobile/scrcpy/releases/download/v$SCRCPY_VERSION/scrcpy-server-v$SCRCPY_VERSION"
  verify "$SERVER.part" || { rm -f "$SERVER.part"; echo "scrcpy-server download doesn't match its checksum; not using it" >&2; exit 1; }
  mv "$SERVER.part" "$SERVER"
fi

# adb, bundled so the Mac needs nothing installed besides Hop.app. Taken from an Android SDK or Homebrew already on the
# build machine (GitHub's macOS runners have the SDK, installed with Google's checksums by sdkmanager); Hop prefers
# this copy and falls back to an installed adb when a build doesn't have one.
ADB_SRC=""
for c in "$ADB" "$ANDROID_HOME/platform-tools/adb" "$ANDROID_SDK_ROOT/platform-tools/adb" \
         "$HOME/Library/Android/sdk/platform-tools/adb" "$(command -v adb 2>/dev/null)"; do
  [ -n "$c" ] && [ -x "$c" ] && { ADB_SRC="$c"; break; }
done
[ -z "$ADB_SRC" ] && [ "$BUNDLE_ADB" = 1 ] && { echo "BUNDLE_ADB=1 but no adb found (set ADB=/path/to/adb)" >&2; exit 1; }

ARCHS="${ARCHS:-arm64 x86_64}"
ARCH_FLAGS=""; for a in $ARCHS; do ARCH_FLAGS="$ARCH_FLAGS --arch $a"; done
swift build -c release $ARCH_FLAGS
BIN=$(swift build -c release $ARCH_FLAGS --show-bin-path)
APP=build/Hop.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Hop" "$APP/Contents/MacOS/Hop"
cp Info.plist "$APP/Contents/Info.plist"
cp Hop.icns "$APP/Contents/Resources/Hop.icns"
cp "$SERVER" "$APP/Contents/Resources/scrcpy-server"
echo "$SCRCPY_VERSION" > "$APP/Contents/Resources/scrcpy-server.version"
cp ThirdParty/scrcpy-LICENSE.txt "$APP/Contents/Resources/scrcpy-LICENSE.txt"
if [ -n "$ADB_SRC" ]; then
  mkdir -p "$APP/Contents/Helpers"
  cp -L "$ADB_SRC" "$APP/Contents/Helpers/adb" && chmod 755 "$APP/Contents/Helpers/adb"
  # It must run natively on every architecture the app is built for (no Rosetta on an Apple-silicon Mac)
  for a in $ARCHS; do
    lipo "$APP/Contents/Helpers/adb" -verify_arch "$a" 2>/dev/null || {
      echo "adb at $ADB_SRC has no $a slice ($(lipo -archs "$ADB_SRC" 2>/dev/null)); not bundling it" >&2
      [ "$BUNDLE_ADB" = 1 ] && exit 1; rm -rf "$APP/Contents/Helpers"; ADB_SRC=""; break; }
  done
fi
if [ -n "$ADB_SRC" ]; then
  ADB_DIR=$(dirname "$(readlink -f "$ADB_SRC" 2>/dev/null || echo "$ADB_SRC")")
  [ -f "$ADB_DIR/NOTICE.txt" ] && cp "$ADB_DIR/NOTICE.txt" "$APP/Contents/Resources/adb-NOTICE.txt"
  # Keep Google's own signature if it has one; nested code only needs a valid signature for the app's seal
  codesign --verify "$APP/Contents/Helpers/adb" 2>/dev/null || codesign --force --sign - "$APP/Contents/Helpers/adb"
  ADB_NOTE=", adb $("$APP/Contents/Helpers/adb" version 2>/dev/null | sed -n 's/^Version //p' | head -1) bundled"
fi
codesign --force --sign - "$APP"
echo "Built $APP for $ARCHS (scrcpy-server v$SCRCPY_VERSION${ADB_NOTE})"
