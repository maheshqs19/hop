#!/bin/sh
# Builds a universal (Apple silicon + Intel) Hop.app into build/, ad-hoc signed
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

swift build -c release --arch arm64 --arch x86_64
APP=build/Hop.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/apple/Products/Release/Hop "$APP/Contents/MacOS/Hop"
cp Info.plist "$APP/Contents/Info.plist"
cp Hop.icns "$APP/Contents/Resources/Hop.icns"
cp "$SERVER" "$APP/Contents/Resources/scrcpy-server"
echo "$SCRCPY_VERSION" > "$APP/Contents/Resources/scrcpy-server.version"
cp ThirdParty/scrcpy-LICENSE.txt "$APP/Contents/Resources/scrcpy-LICENSE.txt"
codesign --force --sign - "$APP"
echo "Built $APP (scrcpy-server v$SCRCPY_VERSION bundled)"
