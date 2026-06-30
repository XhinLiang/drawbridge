#!/usr/bin/env bash
# Privileged spike driver. Run with:  sudo bash spike/run-spike.sh
#
# Validates the pf architecture on THIS Mac. Bounded + self-cleaning:
#  - touches only an isolated anchor "drawbridge-spike" (one rdr on port 9443),
#    never your main pf ruleset;
#  - triggers a locally-originated connection to a real external IP:9443;
#  - prints ORIGINAL DST via DIOCNATLOOK;
#  - flushes the anchor and restores pf enable-state on exit.
set -uo pipefail
cd "$(dirname "$0")/.."
ANCHOR="drawbridge-spike"
TRIGGER_IP="1.1.1.1"

cleanup() {
    pfctl -a "$ANCHOR" -F all >/dev/null 2>&1
    [ "${PF_WAS_ON:-yes}" = no ] && pfctl -d >/dev/null 2>&1
}
trap cleanup EXIT

PF_WAS_ON=$(pfctl -s info 2>/dev/null | grep -q "Status: Enabled" && echo yes || echo no)
[ "$PF_WAS_ON" = no ] && pfctl -e >/dev/null 2>&1

echo "rdr pass inet proto tcp from any to any port 9443 -> 127.0.0.1 port 8443" \
    | pfctl -a "$ANCHOR" -f - 2>/dev/null

./spike/redirect_spike_vendored & SPIKE=$!
sleep 1
nc -w3 "$TRIGGER_IP" 9443 </dev/null >/dev/null 2>&1 || true
wait $SPIKE; RC=$?
echo "--- spike exit code: $RC (0 = GO, 4 = NO-GO/local-rdr-not-captured, 2 = need root, 3 = DIOCNATLOOK ABI mismatch) ---"
exit $RC
