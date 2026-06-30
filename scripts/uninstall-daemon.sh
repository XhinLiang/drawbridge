#!/usr/bin/env bash
# Remove the drawbridge-daemon LaunchDaemon and flush its pf anchor.
# Run with:  sudo bash scripts/uninstall-daemon.sh
set -uo pipefail
[ "$(id -u)" -eq 0 ] || { echo "must run as root"; exit 1; }

PLIST=/Library/LaunchDaemons/io.drawbridge.daemon.plist
launchctl bootout system "$PLIST" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
pfctl -a drawbridge -F all 2>/dev/null || true
rm -f "$PLIST" /usr/local/libexec/drawbridge-daemon
echo "uninstalled. (config left at /Library/Application Support/Drawbridge/)"
