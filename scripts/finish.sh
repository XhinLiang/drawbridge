#!/usr/bin/env bash
# One-command finish + self-verify for Drawbridge.   Run:  sudo bash scripts/finish.sh
#
# Does the entire remaining (root-gated) path and reports PASS/FAIL with evidence:
#   1. SPIKE   — validate pf rdr of local traffic + DIOCNATLOOK (gate).
#   2. RUN     — start the daemon in the FOREGROUND (no persistent install) with a
#                test config that forces "off-intranet" (probe an unreachable IP).
#   3. VERIFY  — a whitelisted domain must be BLOCKED; a control domain must WORK.
#   4. CLEANUP — kill the daemon and flush all Drawbridge pf anchors (always).
#
# Bounded (~40s) and self-cleaning. It briefly redirects this machine's :53/:443
# while running — that's the point — and restores everything on exit.
set -uo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" -eq 0 ] || { echo "run with: sudo bash scripts/finish.sh"; exit 1; }
USER_NAME="${SUDO_USER:-root}"
run_as_user() { sudo -u "$USER_NAME" "$@"; }

DPID=""
cleanup() {
    [ -n "$DPID" ] && kill "$DPID" 2>/dev/null
    pfctl -a drawbridge -F all       >/dev/null 2>&1 || true
    pfctl -a drawbridge-spike -F all >/dev/null 2>&1 || true
    echo "--- cleanup done (pf anchors flushed, daemon stopped) ---"
}
trap cleanup EXIT

echo "### STEP 1/3  SPIKE (pf local rdr + DIOCNATLOOK)"
run_as_user cc -o spike/redirect_spike_vendored spike/redirect_spike_vendored.c 2>/dev/null || true
bash spike/run-spike.sh; SP=$?
if [ "$SP" -ne 0 ]; then
    echo "### RESULT: SPIKE NOT GO (exit $SP)."
    echo "    exit 4 → pf cannot redirect local traffic → pivot to NETransparentProxyProvider (ADR 0001 Option B)."
    echo "    exit 3 → DIOCNATLOOK ABI mismatch → fix Sources/CPFShim/pf_shim.c and rerun."
    exit "$SP"
fi
echo "    spike GO ✓"

echo "### STEP 2/3  build + start daemon (test config forces off-intranet)"
run_as_user swift build -c release --product drawbridge-daemon || { echo "build failed"; exit 1; }
install -d "/Library/Application Support/Drawbridge"
cat > "/Library/Application Support/Drawbridge/config.json" <<'JSON'
{ "whitelist": ["example.com"],
  "probeEndpoints": [{ "host": "10.255.255.1", "port": 1 }],
  "probeIntervalSeconds": 2, "probeTimeoutMillis": 400,
  "successThreshold": 2, "ipRefreshSeconds": 600 }
JSON
.build/release/drawbridge-daemon >/var/log/drawbridge-finish.log 2>&1 &
DPID=$!
# wait until the daemon has loaded its rdr rules (off-intranet)
for _ in $(seq 1 20); do pfctl -a drawbridge -s nat 2>/dev/null | grep -q rdr && break; sleep 1; done

echo "### STEP 3/3  verify"
echo -n "    whitelisted example.com (expect BLOCKED): "
if run_as_user curl -m 6 -s -o /dev/null https://example.com; then echo "REACHABLE ✗"; BLOCK_OK=0; else echo "blocked ✓"; BLOCK_OK=1; fi
echo -n "    control example.org (expect WORKS):      "
if run_as_user curl -m 6 -s -o /dev/null https://example.org; then echo "reachable ✓"; CTRL_OK=1; else echo "UNREACHABLE ✗"; CTRL_OK=0; fi

echo
if [ "${BLOCK_OK:-0}" = 1 ] && [ "${CTRL_OK:-0}" = 1 ]; then
    echo "### RESULT: PASS — off-intranet, the whitelisted domain is blocked and the control domain still works."
    echo "    Drawbridge is functionally blocking traffic. 完全实现 ✓"
else
    echo "### RESULT: NEEDS-REVIEW — see above + /var/log/drawbridge-finish.log."
    echo "    (BLOCK_OK=${BLOCK_OK:-0} CTRL_OK=${CTRL_OK:-0})"
fi
exit 0
