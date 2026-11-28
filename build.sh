#!/bin/bash
# Builds ClaudePad.app (universal: Apple silicon + Intel).
#   ./build.sh           build into build/ClaudePad.app
#   ./build.sh install   also copy it to ~/Applications/ClaudePad.app
#
# Signing: macOS ties the Accessibility grant to the app's signature. A real
# signing identity keeps that grant across rebuilds. Ad-hoc signing ("-") works,
# but then you must switch Accessibility off and on again after every rebuild.
# Identity, first match wins: $CLAUDEPAD_SIGN_IDENTITY, the contents of
# .signing-identity (git-ignored), the first Apple Development or Developer ID
# identity in your keychain, else ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/ClaudePad.app"
rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" build/obj

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14" \
    -framework IOKit -framework AppKit -framework CoreGraphics \
    -o "build/obj/claudepad-$arch" Sources/main.swift
done
lipo -create -output "$APP/Contents/MacOS/claudepad" build/obj/claudepad-arm64 build/obj/claudepad-x86_64
cp Info.plist "$APP/Contents/Info.plist"

IDENTITY="${CLAUDEPAD_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -f .signing-identity ]; then
  IDENTITY=$(tr -d '[:space:]' < .signing-identity)
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"(Apple Development|Developer ID Application):/ {print $2; exit}')
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
  echo "note: no signing identity found, so the app is ad-hoc signed." >&2
  echo "      After each rebuild, switch ClaudePad off and on in Accessibility." >&2
fi
codesign --force --options runtime --entitlements Entitlements.plist --sign "$IDENTITY" "$APP"
echo "built $APP"

if [ "${1:-}" = "install" ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/ClaudePad.app
  cp -R "$APP" ~/Applications/ClaudePad.app
  echo "installed ~/Applications/ClaudePad.app"
fi
