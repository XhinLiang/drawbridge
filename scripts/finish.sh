#!/usr/bin/env bash
# Deprecated pf-era acceptance wrapper.
#
# The active Drawbridge implementation uses raw utun/TUN, not pf rdr. Keep this
# filename as a compatibility pointer so old notes do not send users through the
# abandoned pf path.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "scripts/finish.sh is deprecated; running the current TUN acceptance instead."
exec bash scripts/finish-tun.sh "$@"
