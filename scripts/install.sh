#!/usr/bin/env bash
# One-command Drawbridge installer (no Xcode, no clone needed):
#
#   curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/install.sh | sudo bash
#
# Downloads the latest prebuilt release, installs Drawbridge.app to
# /Applications, registers the root LaunchDaemon embedded in the bundle
# (on-demand — it only runs while the app is open), and opens the menu-bar app.
#
# This script is self-contained on purpose: it is fetched raw and piped to
# bash, so it cannot assume a repo checkout. Keep it in sync with
# scripts/install-daemon.sh (the from-source path).
set -euo pipefail

REPO="XhinLiang/drawbridge"
APP="/Applications/Drawbridge.app"
BIN=/usr/local/libexec/drawbridge-daemon
PLIST=/Library/LaunchDaemons/io.drawbridge.daemon.plist
CFGDIR="/Library/Application Support/Drawbridge"

[ "$(id -u)" -eq 0 ] || { echo "must run as root: curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/install.sh | sudo bash"; exit 1; }

TMP="$(mktemp -d /tmp/drawbridge-install.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

echo "==> download latest release"
curl -fSL --progress-bar -o "$TMP/Drawbridge.zip"        "https://github.com/$REPO/releases/latest/download/Drawbridge.zip"
curl -fsSL               -o "$TMP/Drawbridge.zip.sha256" "https://github.com/$REPO/releases/latest/download/Drawbridge.zip.sha256"

echo "==> verify checksum"
(cd "$TMP" && shasum -a 256 -c Drawbridge.zip.sha256)

echo "==> install $APP"
pkill -x DrawbridgeApp 2>/dev/null || true
launchctl bootout system "$PLIST" 2>/dev/null || true
rm -rf "$APP"
ditto -xk "$TMP/Drawbridge.zip" /Applications
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

echo "==> install daemon (root LaunchDaemon)"
install -d /usr/local/libexec
install -m 755 "$APP/Contents/MacOS/drawbridge-daemon" "$BIN"
install -d "$CFGDIR"

# Seed an empty config if none exists (empty block list = no-op, safe default).
[ -f "$CFGDIR/config.json" ] || cat > "$CFGDIR/config.json" <<'JSON'
{ "whitelist": [], "probeEndpoints": [], "probeIntervalSeconds": 7,
  "probeTimeoutMillis": 1000, "successThreshold": 2, "ipRefreshSeconds": 600 }
JSON

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>io.drawbridge.daemon</string>
  <key>ProgramArguments</key><array><string>$BIN</string></array>
  <key>MachServices</key><dict><key>io.drawbridge.daemon.xpc</key><true/></dict>
  <key>StandardErrorPath</key><string>/var/log/drawbridge-daemon.log</string>
  <key>StandardOutPath</key><string>/var/log/drawbridge-daemon.log</string>
</dict>
</plist>
EOF
chown root:wheel "$PLIST"; chmod 644 "$PLIST"

# No RunAtLoad/KeepAlive/kickstart on purpose: this registers the Mach service
# with launchd but does not start the daemon. launchd starts it on-demand the
# first time the app connects, and the daemon exits again once the app quits —
# so blocking is only active while Drawbridge.app is open.
launchctl bootstrap system "$PLIST" 2>/dev/null || launchctl load -w "$PLIST"

echo "==> open the menu-bar app"
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    sudo -u "$SUDO_USER" open "$APP" || true
else
    echo "   (open it yourself: open $APP)"
fi

echo
echo "Drawbridge installed."
echo "  arming    : blocking is active only while Drawbridge.app is open (quit = disarmed)"
echo "  configure : click the menu-bar lock icon → Edit block list (⌘,)"
echo "  logs      : /var/log/drawbridge-daemon.log"
echo "  uninstall : curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/uninstall.sh | sudo bash"
