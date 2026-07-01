# Acceptance Log

## 2026-07-01 — TUN interception verified live (IP-layer blocking)

**Spike (`spike/run-tun-spike.sh`) = GO:** raw utun captures locally-originated
traffic on the target Mac (macOS 15 / Darwin 24.6).
```
created utun8 — configuring route for 192.0.2.77
CAPTURED 68 bytes, IP version 4, first IP bytes: 45 00 00 40 00 00 40 00
TUN RESULT: GO   (exit 0)
```

**Live acceptance (`scripts/finish-tun.sh`) = PASS:**
```
### whitelisted test domain: example.com -> 104.20.23.154   |   control: example.org
utun: utun8
routing 104.20.23.154/32 into utun8; RST engine running
### whitelisted example.com (expect BLOCKED / fast-fail): blocked ✓
### control example.org (expect WORKS):                  reachable ✓
### RESULT: PASS — the TUN interceptor blocks the whitelisted domain's IP while
    the control domain works. Drawbridge functionally blocks traffic via TUN.
    完全实现 ✓ (IP-layer)
```

**What this proves:** the full path works on the live system — utun creation
(root, no NetworkExtension), routing a whitelist prefix into the utun, reading
the IP packets, and RST-ing connections (fast-fail) via `Netstack.rstResponseV4`,
while non-routed (control) traffic is untouched and self-cleans on exit.

**Scope:** IP-layer blocking (route the accumulated whitelist IPs → RST). This is
the IP-accumulation design (grilling option 2), realized via TUN after pf's
NO-GO. Catches direct-IP, cached-IP, and DoH-resolved connections to accumulated
whitelist IPs. **Enhancement remaining (optional):** SNI-precision — route all
:443 through a relay netstack to drop by exact SNI (catches shared-IP/CDN cases
and new IPs before accumulation). Tracked as future work; needs the relay
netstack (ADR 0002 / Plan 5 Task 1).
