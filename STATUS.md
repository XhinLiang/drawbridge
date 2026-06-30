# Drawbridge — Build Status

_Last updated during the Superpowers plan/execute pass._

## What's done & verified here (Swift CLI, no Xcode/root)

| Layer | State | Verification |
|---|---|---|
| **DrawbridgeCore** (policy engine) | ✅ implemented | 56 unit tests green |
| **DrawbridgeCore** (wire parsers + PolicyEngine) | ✅ implemented | (incl. in the 56) |
| **DrawbridgeDaemon** (full daemon) | ✅ code-complete | `swift build` links; 7 daemon-side unit tests green (63 total) |
| **DrawbridgeIPC** (shared XPC types) | ✅ implemented | builds |
| **Drawbridge.app** (menu-bar UI) | ✅ sources written | typecheck-clean vs macOS 13 SDK |

Run it: `swift test` → **63 tests pass**. `swift build` → daemon links.

## What needs YOUR machine (cannot run in a CLT-only / non-root sandbox)

1. **GO/NO-GO spike (root)** — `spike/README.md`. Validates that macOS pf can
   redirect locally-originated TCP to a local listener and that `DIOCNATLOOK`
   recovers the original destination. **Do this first** — it gates the whole pf
   architecture and confirms the vendored ABI in `Sources/CPFShim/pf_shim.c`
   (the CLT SDK lacks `net/pfvar.h`, so the struct/ioctl are reproduced by hand).
2. **Daemon runtime (root)** — pf rules, transparent proxies, DIOCNATLOOK only
   work as root with launchd-registered MachServices.
3. **App build (Xcode)** — `app/BUILD.md`. Signing + app bundle + `SMAppService`
   need full Xcode; the embedded daemon must be signed too.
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

## Plans

All four under `docs/superpowers/plans/`:
1. `2026-06-30-drawbridge-core.md` — policy engine ✅ executed
2. `2026-07-01-drawbridge-parsers.md` — wire parsers ✅ executed
3. `2026-07-01-drawbridge-daemon.md` — daemon ✅ code-complete (spike/runtime pending root)
4. `2026-07-01-drawbridge-app.md` — app ✅ sources written (build pending Xcode)
