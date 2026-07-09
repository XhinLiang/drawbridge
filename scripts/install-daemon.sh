#!/usr/bin/env bash
# Install drawbridge-daemon as a plain root LaunchDaemon.
#
# No SMAppService, no Developer ID, no notarization — appropriate for personal
# use ("自己用，不需要审核"). Run with:  sudo bash scripts/install-daemon.sh
#
# PREREQUISITE: validate the current TUN path with:
#   sudo bash spike/run-tun-spike.sh
#   sudo bash scripts/finish-tun.sh
#
# The old pf spike is historical only; the current daemon enforces through raw
# utun + routes + packet responses.
set -euo pipefail
cd "$(dirname "$0")/.."

[ "$(id -u)" -eq 0 ] || { echo "must run as root: sudo bash scripts/install-daemon.sh"; exit 1; }

BIN_SRC=".build/release/drawbridge-daemon"
[ -x "$BIN_SRC" ] || { echo "build first (as your user): swift build -c release --product drawbridge-daemon"; exit 1; }

BIN=/usr/local/libexec/drawbridge-daemon
PLIST=/Library/LaunchDaemons/io.drawbridge.daemon.plist
CFGDIR="/Library/Application Support/Drawbridge"

install -d /usr/local/libexec
install -m 755 "$BIN_SRC" "$BIN"
install -d "$CFGDIR"

# Seed an empty config if none exists (empty whitelist = no-op, safe default).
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

# No RunAtLoad/KeepAlive: on-demand. launchd starts the daemon the first time
# a client connects to the advertised Mach service and it exits again once the
# app's session drops (DaemonController.sessionClosed → exit).
launchctl bootout system "$PLIST" 2>/dev/null || true
launchctl bootstrap system "$PLIST" 2>/dev/null || launchctl load -w "$PLIST"
echo "registered (on-demand — no RunAtLoad/KeepAlive). logs: /var/log/drawbridge-daemon.log"
echo "the daemon starts when Drawbridge.app connects and exits again when it quits."
echo "edit config: $CFGDIR/config.json  (open the app, or: sudo launchctl kickstart -k system/io.drawbridge.daemon)"
