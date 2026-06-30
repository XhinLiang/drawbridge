# Drawbridge — Build Status

_Last updated during the Superpowers plan/execute pass._

## What's done & verified here (Swift CLI, no Xcode/root)

| Layer | State | Verification |
|---|---|---|
| **DrawbridgeCore** (policy engine) | ✅ implemented | 56 unit tests green |
| **DrawbridgeCore** (wire parsers + PolicyEngine) | ✅ implemented | (incl. in the 56) |
| **DrawbridgeDaemon** (full daemon) | ✅ built + runs | links; **launches, binds both proxy sockets (`UDP :53535` DNS, `TCP :54443` SNI), runs its real logic up to the root-gated pf call** (non-root: `/dev/pf: Permission denied`, no crash); 7 daemon unit tests green |
| **DrawbridgeIPC** (shared XPC types) | ✅ implemented | builds |
| **Drawbridge.app** (menu-bar UI) | ✅ **built + signed + runs** | `scripts/build-app.sh` → ad-hoc-signed `build/Drawbridge.app` (daemon embedded); `codesign --verify` passes; app binary launches the SwiftUI runloop without crashing |

Run it:
- `swift test` → **63 tests pass**
- `swift build` → daemon + app link
- `./scripts/build-app.sh` → produces a signed `build/Drawbridge.app`

**Xcode is NOT required to build the app** — the CLT Swift toolchain compiles +
links it, and `codesign` ad-hoc-signs the bundle. Xcode/Developer-ID is only
needed to make `SMAppService` accept the daemon registration (ad-hoc signatures
are rejected by SMAppService).

## What needs YOUR machine (genuine hard walls — not buildable in a non-root sandbox)

1. **GO/NO-GO spike (root)** — `spike/README.md`. Validates that macOS pf can
   redirect locally-originated TCP to a local listener and that `DIOCNATLOOK`
   recovers the original destination. **Do this first** — it gates the whole pf
   architecture and confirms the vendored ABI in `Sources/CPFShim/pf_shim.c`
   (the CLT SDK lacks `net/pfvar.h`, so the struct/ioctl are reproduced by hand).
2. **Daemon runtime (root)** — pf rules, transparent proxies, DIOCNATLOOK only
   work as root. Confirmed locally: the daemon runs but hits `/dev/pf:
   Permission denied` without root.
3. **`SMAppService` registration (Developer ID)** — the app builds + ad-hoc-signs
   here, but SMAppService rejects ad-hoc signatures. Re-sign with a Developer ID
   (swap `-s -` for your identity in `scripts/build-app.sh`) and move the app to
   `/Applications` to register the daemon. See `app/BUILD.md`.
4. **End-to-end acceptance** — on/off-intranet transitions, in-flight kill,
   KeepAlive crash recovery (Plan 4, Task 7).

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
