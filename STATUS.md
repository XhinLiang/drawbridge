# Drawbridge — Build Status

_Last updated during the Superpowers plan/execute pass._

## ✅ 2026-07-01 — FUNCTIONAL BLOCKING VERIFIED LIVE (IP-layer)

The pf architecture failed (spike NO-GO: macOS pf can't redirect local traffic),
so the interception pivoted to a **raw utun (TUN)** — root only, no
NetworkExtension. **Verified end-to-end on the live system** (`finish-tun.sh` =
PASS): a whitelisted domain's traffic is blocked while a control domain works.
See `docs/acceptance-log.md` and ADR 0002.

- **Interception primitive:** raw utun + routes + RST engine (`Netstack.rstResponseV4`).
- **Scope now:** IP-layer blocking (accumulate whitelist IPs → route into utun →
  RST). Catches direct-IP / cached-IP / DoH-resolved connections to those IPs.
- **Optional enhancement:** SNI-precision (relay netstack) — not required for the
  core goal; tracked in ADR 0002 / Plan 5 Task 1.

The sections below predate the pf→TUN pivot; the pf-specific parts (PFController,
PFRuleRenderer, CPFShim, pf spike) are retained in-repo but no longer wired.

---

## What's done & verified here (Swift CLI, no Xcode/root)

| Layer | State | Verification |
|---|---|---|
| **DrawbridgeCore** (policy engine) | ✅ implemented | 56 unit tests green |
| **DrawbridgeCore** (wire parsers + PolicyEngine) | ✅ implemented | (incl. in the 56) |
| **DrawbridgeDaemon** (full daemon) | ✅ built + runs | links; **launches, binds both proxy sockets (`UDP :53535` DNS, `TCP :54443` SNI), runs its real logic up to the root-gated pf call** (non-root: `/dev/pf: Permission denied`, no crash); 7 daemon unit tests green |
| **DrawbridgeIPC** (shared XPC types) | ✅ implemented | builds |
| **Drawbridge.app** (menu-bar UI) | ✅ **built + signed + runs** | `scripts/build-app.sh` → ad-hoc-signed `build/Drawbridge.app` (daemon embedded); `codesign --verify` passes; app binary launches the SwiftUI runloop without crashing |

**Both blocking layers are functionally verified end-to-end (live sockets, no root):**
- DNS: a real UDP query for a whitelist domain → `NXDOMAIN` on the wire
  (`DNSProxyIntegrationTests`).
- SNI: a real TCP ClientHello with a whitelist SNI → the proxy drops + reports it
  (`SNIProxyIntegrationTests`, original-dst injected).

So the interception **decision logic works**. The only unproven layer is the pf
`rdr` that *routes* the OS's traffic into these (working) proxies + the SNI
`DIOCNATLOOK` original-dst recovery — both genuinely root-gated.

Run it:
- `swift test` → **67 tests pass**
- `swift build` → daemon + app link
- `./scripts/build-app.sh` → produces a signed `build/Drawbridge.app`

**Xcode is NOT required to build the app** — the CLT Swift toolchain compiles +
links it, and `codesign` ad-hoc-signs the bundle. Xcode/Developer-ID is only
needed to make `SMAppService` accept the daemon registration (ad-hoc signatures
are rejected by SMAppService).

## What needs YOUR machine — now just `sudo` (no Developer ID required)

The functional path for personal use needs **only your `sudo` password** — the
daemon installs as a plain root LaunchDaemon, so no Developer ID / SMAppService.
Run these in this session with the `!` prefix and I'll verify each result:

```
! sudo bash spike/run-spike.sh                          # 1. validate pf (GO?)
  swift build -c release --product drawbridge-daemon    # 2. build (as you)
! sudo bash scripts/install-daemon.sh                   # 3. install + load daemon
  # 4. edit /Library/Application Support/Drawbridge/config.json: add a whitelist
  #    suffix + an intranet probe IP:port, then:
! sudo launchctl kickstart -k system/io.drawbridge.daemon
  # 5. off-VPN, curl the whitelist domain → should fail fast; others → fine
```

Remaining hard requirements (all need root, which only you can grant here):

1. **GO/NO-GO spike (root)** — `spike/run-spike.sh` (one command, self-cleaning).
   Gates the architecture + confirms the vendored `DIOCNATLOOK` ABI. If NO-GO →
   pivot to `NETransparentProxyProvider` (ADR 0001 Option B; that one *does* need
   a Developer ID + entitlement).
2. **Daemon runtime (root)** — confirmed locally it runs but hits `/dev/pf:
   Permission denied` without root.
3. **End-to-end acceptance** — on/off-intranet transitions, in-flight kill,
   KeepAlive crash recovery.

**`SMAppService` + Developer ID is now OPTIONAL** — only for a nicer install UX
(`app/BUILD.md`); the LaunchDaemon path above replaces it for personal use.

## Known carried TODOs

- Daemon `CodeSigning.client(_:satisfies:)` is permissive in DEBUG — implement
  `SecCode` audit-token verification before real use.
- Daemon runs as root → `user != 0` pf clause excludes all root traffic (user
  apps run non-root and are still intercepted); dedicated relay uid is optional
  hardening.
- IPv6 transparent relay in `SNIProxy` stubbed (pf still blocks v6 by IP).
- DNS ECH suppression: implemented as **qtype-agnostic NXDOMAIN** for whitelist
  names (supersedes DESIGN's "strip HTTPS/ECH records" — avoids DNS-compression
  hazards). See `docs/superpowers/plans/2026-07-01-drawbridge-parsers.md`.
- **pf rule syntax validated** against real `pfctl -n -f` (parse-only, no root).
  Caught + fixed: macOS pf rejects a `user` clause on `rdr` rules, so it's kept
  only on the `block` rules. **Open (root spike):** since `user` can't scope
  rdr, the daemon's own forwarded :53 / relayed :443 traffic could loop — the
  exemption mechanism must be finalized during the spike (see `spike/README.md`).

## Plans

All four under `docs/superpowers/plans/`:
1. `2026-06-30-drawbridge-core.md` — policy engine ✅ executed
2. `2026-07-01-drawbridge-parsers.md` — wire parsers ✅ executed
3. `2026-07-01-drawbridge-daemon.md` — daemon ✅ code-complete (spike/runtime pending root)
4. `2026-07-01-drawbridge-app.md` — app ✅ sources written (build pending Xcode)
