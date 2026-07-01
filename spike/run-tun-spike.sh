#!/usr/bin/env bash
# TUN GO/NO-GO spike driver.  Run with:  sudo bash spike/run-tun-spike.sh
#
# Confirms a raw utun (no NetworkExtension) captures locally-originated traffic:
#  - the spike creates a utun and prints its name;
#  - we bring it up, point a route for a test IP at it;
#  - we generate a connection to that IP;
#  - the spike must read the IP packet off the utun → GO.
# Self-cleaning: removes the test route on exit; the utun disappears when the
# spike process exits (its fd owns it).
set -uo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" -eq 0 ] || { echo "run with: sudo bash spike/run-tun-spike.sh"; exit 1; }

TEST_IP="192.0.2.77"   # TEST-NET-1, guaranteed not real
LOG="$(mktemp)"; IFACE=""
cleanup() {
    [ -n "$IFACE" ] && route -n delete -host "$TEST_IP" >/dev/null 2>&1
    [ -n "${SPIKE:-}" ] && kill "$SPIKE" 2>/dev/null
    rm -f "$LOG"
    echo "--- cleanup done ---"
}
trap cleanup EXIT

./spike/utun_spike >"$LOG" 2>&1 & SPIKE=$!

# wait for the utun name to appear
for _ in $(seq 1 20); do IFACE=$(sed -n 's/^utun: //p' "$LOG"); [ -n "$IFACE" ] && break; sleep 0.3; done
if [ -z "$IFACE" ]; then echo "utun not created:"; cat "$LOG"; exit 2; fi
echo "created $IFACE — configuring route for $TEST_IP"

ifconfig "$IFACE" 10.255.0.1 10.255.0.2 up
route -n add -host "$TEST_IP" -interface "$IFACE" >/dev/null 2>&1

# trigger locally-originated traffic to the test IP (routes into the utun)
nc -w2 "$TEST_IP" 9999 </dev/null >/dev/null 2>&1 || true

# wait for the spike to report
for _ in $(seq 1 15); do grep -q "TUN RESULT" "$LOG" && break; sleep 0.5; done
wait "$SPIKE"; RC=$?
echo "----- spike output -----"; cat "$LOG"; echo "------------------------"
echo "--- tun spike exit: $RC (0 = GO, 4 = NO-GO/no-capture, 2 = need root/utun failed) ---"
exit "$RC"
