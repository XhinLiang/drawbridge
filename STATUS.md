# Drawbridge — Build Status

_Last updated after the pf→TUN documentation alignment pass._

## 2026-07-01 — Current Implementation

The pf architecture failed (`spike/run-spike.sh` = NO-GO: macOS pf `rdr` cannot
redirect locally-originated traffic). Drawbridge now uses a **raw utun/TUN**
interceptor: root only, no NetworkExtension, no Developer ID requirement for the
plain LaunchDaemon path.

Live verification passed via `scripts/finish-tun.sh`: traffic to a whitelisted
domain's routed IP is blocked, while a control domain remains reachable. See
`docs/acceptance-log.md`.

Current enforcement scope:

- **Primitive:** raw utun + route management + packet responses.
- **Main path:** accumulate whitelist-derived IP prefixes, route those prefixes
  into the utun while off-intranet, and return TCP RST for SYN packets.
- **DNS path:** if DNS packets for whitelist names are routed into the utun, the
  packet netstack returns NXDOMAIN.
- **Coverage:** catches direct-IP, cached-IP, and DoH-resolved connections once
  the target IP is in the accumulated prefix set.
- **Known limitation:** no SNI-precision relay is currently wired; shared-IP/CDN
  cases and first contact with a new IP depend on IP accumulation.

The legacy pf components (`PFController`, `PFRuleRenderer`, `CPFShim`,
`DNSProxy`, `SNIProxy`, and the pf spike) remain in the repository as historical
or test-covered code, but they are not the current interception path.

## What Is Implemented

| Layer | State | Notes |
|---|---|---|
| `DrawbridgeCore` | Implemented | Config validation, domain matching, intranet state machine, DNS/SNI/IP/TCP/UDP parsing, packet builders |
| `DrawbridgeDaemon` | Implemented | raw utun, routes, RST/NXDOMAIN packet engine, IP accumulation, intranet probing, XPC, pause/resume, captive portal flag |
| `DrawbridgeIPC` | Implemented | Shared XPC types and client/server protocol |
| `Drawbridge.app` | Implemented | Menu-bar UI, settings, block log, pause/resume, captive portal notification |

## Verification Commands

Run it:

```bash
swift test
swift build
./scripts/build-app.sh
```

Root-only live checks:

```bash
sudo bash spike/run-tun-spike.sh
sudo bash scripts/finish-tun.sh
```

The app does not require Xcode to build. The CLI build script produces an
ad-hoc-signed `build/Drawbridge.app`. `SMAppService` registration still requires
a real signature, but the personal-use LaunchDaemon path does not.

## Personal-Use Install

```bash
swift build -c release --product drawbridge-daemon
sudo bash scripts/install-daemon.sh
sudo launchctl kickstart -k system/io.drawbridge.daemon
```

Then edit:

```text
/Library/Application Support/Drawbridge/config.json
```

Required config:

- `whitelist`: domain suffixes to protect.
- `probeEndpoints`: stable intranet-only `IP:port` endpoints.

## Known TODOs

- Implement production-grade `SecCode` audit-token verification in
  `XPCService`; DEBUG remains permissive.
- Reconcile `IPAccumulator` config updates fully. `applyNewConfig` currently
  updates the controller's config and matcher, but the accumulator instance is
  initialized with its original config.
- Add SNI-precision over TUN if shared-IP/CDN first-contact coverage becomes
  required. The current verified path is IP-layer blocking.
- Extend packet responses beyond the current IPv4-focused RST/NXDOMAIN paths if
  IPv6 enforcement is required.
