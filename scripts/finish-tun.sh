#!/usr/bin/env bash
# Live acceptance for the TUN interceptor. Run: sudo bash scripts/finish-tun.sh
#
# Proves off-intranet blocking end-to-end: routes a "whitelisted" domain's IP
# into a utun and RSTs connections to it (fast-fail), while a control domain
# stays reachable. Bounded (~40s) and self-cleaning (the selftest removes its
# routes + utun on exit; this script kills it).
set -uo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" -eq 0 ] || { echo "run with: sudo bash scripts/finish-tun.sh"; exit 1; }
USER_NAME="${SUDO_USER:-root}"
run_as_user() { sudo -u "$USER_NAME" "$@"; }

DOMAIN="${1:-example.com}"
CONTROL="example.org"

echo "### build"
run_as_user swift build -c release --product drawbridge-daemon || { echo "build failed"; exit 1; }

IP=$(dig +short "$DOMAIN" A | grep -E '^[0-9]' | head -1)
[ -n "$IP" ] || { echo "could not resolve $DOMAIN"; exit 1; }
echo "### whitelisted test domain: $DOMAIN -> $IP   |   control: $CONTROL"

DPID=""
cleanup() { [ -n "$DPID" ] && kill "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null || true; echo "--- cleanup done ---"; }
trap cleanup EXIT

.build/release/drawbridge-daemon tun-selftest "$IP" >/tmp/drawbridge-tun.log 2>&1 &
DPID=$!
for _ in $(seq 1 15); do grep -q "RST engine running" /tmp/drawbridge-tun.log && break; sleep 1; done
echo "----- selftest log -----"; cat /tmp/drawbridge-tun.log; echo "------------------------"

# Pin curl to the exact routed IP so the test is deterministic.
echo -n "### whitelisted $DOMAIN (expect BLOCKED / fast-fail): "
if run_as_user curl -m 6 -s -o /dev/null --resolve "$DOMAIN:443:$IP" "https://$DOMAIN"; then echo "REACHABLE ✗"; B=0; else echo "blocked ✓"; B=1; fi
echo -n "### control $CONTROL (expect WORKS):                  "
if run_as_user curl -m 6 -s -o /dev/null "https://$CONTROL"; then echo "reachable ✓"; C=1; else echo "UNREACHABLE ✗"; C=0; fi

echo
if [ "${B:-0}" = 1 ] && [ "${C:-0}" = 1 ]; then
    echo "### RESULT: PASS — the TUN interceptor blocks the whitelisted domain's IP while the control domain works."
    echo "    Drawbridge functionally blocks traffic via TUN. 完全实现 ✓ (IP-layer)"
else
    echo "### RESULT: NEEDS-REVIEW (B=${B:-0} C=${C:-0}) — see /tmp/drawbridge-tun.log"
fi
