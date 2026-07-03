# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

No Xcode required — everything works with the Swift CLI toolchain on macOS 13+.

```bash
swift test                                   # full unit/integration suite (no root needed)
swift test --filter PolicyEngineTests        # single test class
swift test --filter PolicyEngineTests/testX  # single test method

swift build -c release --product drawbridge-daemon
./scripts/build-app.sh                       # → build/Drawbridge.app (ad-hoc signed, daemon embedded)
UNIVERSAL=1 ./scripts/build-app.sh           # arm64+x86_64 fat bundle (per-triple builds + lipo; what CI/release ship)

sudo bash scripts/install-daemon.sh          # install root LaunchDaemon
sudo bash scripts/uninstall-daemon.sh
sudo launchctl kickstart -k system/io.drawbridge.daemon
```

Live acceptance (root, on a real Mac — verifies actual interception):

```bash
sudo bash spike/run-tun-spike.sh             # utun capture GO/NO-GO harness
sudo bash scripts/finish-tun.sh              # end-to-end: blocked domain fails, control domain reachable
```

## Architecture

Drawbridge blocks a configured list of domains/CIDRs **only when the machine is off the intranet/VPN**; on-intranet it is fully transparent. Design priority: fail-closed (block-tight) beats false positives and availability.

Two processes, no NetworkExtension:

- **`drawbridge-daemon`** (root LaunchDaemon) owns all interception state: it creates a raw utun via `PF_SYSTEM`/`com.apple.net.utun_control` (`TunDevice`), routes *only the to-be-blocked* IP prefixes into it (`RouteController`), and answers captured packets from userspace (`TunEngine`) with TCP RST+ACK or DNS NXDOMAIN. Traffic not on the block list never enters the TUN — there is no transparent proxying/forwarding.
- **`DrawbridgeApp`** (menu-bar SwiftUI/AppKit app, sources in `app/Drawbridge/`) is control-plane only: reads status, edits config, pause/resume — all over XPC (`XPCService` in the daemon, protocol in `DrawbridgeIPC`).

State machine (`DaemonController` + `IntranetProber`): intranet presence is decided by TCP-connecting intranet-only `IP:port` probe endpoints. Any failed round → `offIntranet` immediately (fail-closed); returning to `onIntranet` requires `successThreshold` consecutive successes. `onIntranet` removes all Drawbridge routes; `offIntranet` routes the CIDRs accumulated by `IPAccumulator` (periodic DNS resolution of listed domain suffixes, /24-aggregated; literal IPs/CIDRs bypass DNS) into the utun.

Module split:

- `Sources/DrawbridgeCore` — pure, side-effect-free logic: packet parsers/builders (`IPPacket`, `TCPSegment`, `UDPDatagram`, `DNSMessage`, `NetstackBuild`), `PolicyEngine`, `DomainMatcher`, `IntranetStateMachine`, `Config`. This is where the bulk of unit tests live; keep new logic here when it doesn't need syscalls.
- `Sources/DrawbridgeDaemon` — side-effectful daemon components wired together by `DaemonController`.
- `Sources/DrawbridgeIPC` — shared XPC interface between app and daemon.
- `Sources/CTunShim` / `Sources/CPFShim` — C shims for utun and pf ioctls.

## Gotchas

- **The pf path is dead.** `PFController`, `PFRuleRenderer`, `pf_shim`, `spike/run-spike.sh` are retained history: macOS pf `rdr` cannot capture locally-originated traffic (ADR 0001 = NO-GO; ADR 0002 pivoted to raw utun). Do not build new interception features on pf.
- **The config key `whitelist` is actually the block list** (domains/CIDRs to intercept when off-intranet). The name is historical; config lives at `/Library/Application Support/Drawbridge/config.json`. The app saves via XPC and the daemon hot-applies; direct file edits need a daemon restart.
- Current verified enforcement is IPv4 IP-layer blocking. SNI precision over TUN and IPv6 responses are known future work (`docs/DESIGN.md` § 限制与后续增强) — don't claim them in docs/UI.
- `docs/DESIGN.md` is the living design doc (Chinese); `docs/adr/` records the pf→TUN pivot; `docs/superpowers/plans/` are historical implementation plans.
