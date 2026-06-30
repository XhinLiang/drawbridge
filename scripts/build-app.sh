#!/usr/bin/env bash
# Build Drawbridge.app (CLI toolchain only — no Xcode required).
#
# Produces build/Drawbridge.app: the SwiftUI menu-bar app with the root daemon
# embedded, ad-hoc code-signed. This is enough to run the app and have it manage
# the daemon at runtime EXCEPT for SMAppService registration, which needs a real
# Developer ID signature (ad-hoc is rejected by SMAppService), and the actual pf
# interception, which needs root. See STATUS.md.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Drawbridge.app"
CONF="${1:-release}"   # release | debug

echo "==> swift build ($CONF)"
swift build -c "$CONF" --product DrawbridgeApp
swift build -c "$CONF" --product drawbridge-daemon

echo "==> assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Resources"
cp ".build/$CONF/DrawbridgeApp"          "$APP/Contents/MacOS/DrawbridgeApp"
cp ".build/$CONF/drawbridge-daemon"      "$APP/Contents/MacOS/drawbridge-daemon"
cp app/Drawbridge/Info.plist             "$APP/Contents/Info.plist"
cp Resources/io.drawbridge.daemon.plist  "$APP/Contents/Library/LaunchDaemons/io.drawbridge.daemon.plist"

echo "==> code-sign (ad-hoc; swap '-' for a Developer ID to enable SMAppService)"
codesign --force -s - --timestamp=none "$APP/Contents/MacOS/drawbridge-daemon"
codesign --force -s - --timestamp=none --entitlements app/Drawbridge/Drawbridge.entitlements "$APP"

echo "==> verify"
codesign --verify --deep --verbose=2 "$APP"
echo "OK: $APP"
