#!/usr/bin/env bash
# Build Drawbridge.app (CLI toolchain only — no Xcode required).
#
# Produces build/Drawbridge.app: the SwiftUI menu-bar app with the root daemon
# embedded, ad-hoc code-signed. This is enough to run the app and have it manage
# the daemon at runtime EXCEPT for SMAppService registration, which needs a real
# Developer ID signature (ad-hoc is rejected by SMAppService). The actual TUN
# interception needs root. See README.md.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Drawbridge.app"
CONF="${1:-release}"   # release | debug

# UNIVERSAL=1 builds arm64 + x86_64 fat binaries (used by the release
# workflow so a single artifact runs on Apple Silicon and Intel Macs).
# Done as two per-arch builds + lipo rather than `swift build --arch ... --arch ...`
# because the latter needs full Xcode; per-triple builds keep the
# CLI-toolchain-only promise.
if [ "${UNIVERSAL:-0}" = "1" ]; then
    for TRIPLE in arm64-apple-macosx x86_64-apple-macosx; do
        echo "==> swift build ($CONF, $TRIPLE)"
        swift build -c "$CONF" --triple "$TRIPLE" --product DrawbridgeApp
        swift build -c "$CONF" --triple "$TRIPLE" --product drawbridge-daemon
    done
    BIN_DIR="build/universal"
    mkdir -p "$BIN_DIR"
    for B in DrawbridgeApp drawbridge-daemon; do
        lipo -create ".build/arm64-apple-macosx/$CONF/$B" \
                     ".build/x86_64-apple-macosx/$CONF/$B" \
             -output "$BIN_DIR/$B"
    done
else
    echo "==> swift build ($CONF)"
    swift build -c "$CONF" --product DrawbridgeApp
    swift build -c "$CONF" --product drawbridge-daemon
    BIN_DIR=".build/$CONF"
fi

echo "==> assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Resources"
cp "$BIN_DIR/DrawbridgeApp"              "$APP/Contents/MacOS/DrawbridgeApp"
cp "$BIN_DIR/drawbridge-daemon"          "$APP/Contents/MacOS/drawbridge-daemon"
cp app/Drawbridge/Info.plist             "$APP/Contents/Info.plist"
cp app/Drawbridge/AppIcon.icns           "$APP/Contents/Resources/AppIcon.icns"
cp Resources/io.drawbridge.daemon.plist  "$APP/Contents/Library/LaunchDaemons/io.drawbridge.daemon.plist"

echo "==> code-sign (ad-hoc; swap '-' for a Developer ID to enable SMAppService)"
codesign --force -s - --timestamp=none "$APP/Contents/MacOS/drawbridge-daemon"
codesign --force -s - --timestamp=none --entitlements app/Drawbridge/Drawbridge.entitlements "$APP"

echo "==> verify"
codesign --verify --deep --verbose=2 "$APP"
echo "OK: $APP"
