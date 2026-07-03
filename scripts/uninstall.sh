#!/usr/bin/env bash
# One-command Drawbridge uninstaller:
#
#   curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/uninstall.sh | sudo bash
#
# Removes the LaunchDaemon, the daemon binary, and /Applications/Drawbridge.app.
# The config directory is kept so a reinstall picks up the same block list;
# delete it manually if you want a clean slate.
set -uo pipefail

[ "$(id -u)" -eq 0 ] || { echo "must run as root"; exit 1; }

PLIST=/Library/LaunchDaemons/io.drawbridge.daemon.plist

pkill -x DrawbridgeApp 2>/dev/null || true
launchctl bootout system "$PLIST" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
pfctl -a drawbridge -F all 2>/dev/null || true
rm -f "$PLIST" /usr/local/libexec/drawbridge-daemon
rm -rf /Applications/Drawbridge.app

echo "Drawbridge uninstalled."
echo "  config kept at: /Library/Application Support/Drawbridge/"
echo "  remove it too:  sudo rm -rf '/Library/Application Support/Drawbridge'"
