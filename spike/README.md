# Spike Notes

This directory contains both the historical pf spike and the current TUN spike.

## Current spike: raw utun/TUN

The current Drawbridge implementation is based on raw utun/TUN. Run this on the
target Mac with admin rights:

```bash
sudo bash spike/run-tun-spike.sh
```

Pass criteria:

- The script creates a `utun` interface.
- It routes a test IP into that interface.
- It captures a locally-originated packet from that route.
- It exits with `TUN RESULT: GO`.

The end-to-end functional acceptance is:

```bash
sudo bash scripts/finish-tun.sh
```

This verifies that a whitelisted domain's routed IP is blocked while a control
domain remains reachable. The recorded passing output is in
`docs/acceptance-log.md`.

## Historical spike: pf local rdr + DIOCNATLOOK

The old pf architecture was gated by:

```bash
sudo bash spike/run-spike.sh
```

Result on the target Mac: **NO-GO**. macOS pf `rdr` did not capture
locally-originated traffic, so the pf transparent-proxy architecture was
abandoned. The C files and pf config remain for reference:

- `redirect_spike.c`
- `redirect_spike_vendored.c`
- `pf.spike.conf`

Do not use the pf spike as a prerequisite for the current daemon. It documents
why Drawbridge pivoted to raw utun/TUN.
