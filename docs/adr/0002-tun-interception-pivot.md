# ADR 0002 — Interception primitive: pivot from pf to TUN

> **关联 MR**:
> - 不适用

## TL;DR

- ADR 0001 proved pf `rdr` cannot capture locally-originated traffic on the
  target Mac, so Drawbridge moved to raw utun/TUN.
- The implemented path creates a root-owned utun, routes accumulated whitelist
  prefixes into it, and returns packet-layer RST/NXDOMAIN responses.
- This preserves the personal-use constraint: no NetworkExtension entitlement,
  no Developer ID requirement for the plain LaunchDaemon install path.
- The verified scope is IP-layer blocking; SNI-precision over TUN remains an
  optional future enhancement.

**Status:** **ACCEPTED + IMPLEMENTED + VERIFIED LIVE** (2026-07-01). TUN spike =
GO; `scripts/finish-tun.sh` = PASS (whitelisted domain blocked, control reachable
on the live system). See `docs/acceptance-log.md`. SNI-precision relay remains
optional future work.
**Date:** 2026-07-01
**Supersedes:** the pf-rdr interception mechanism (ADR 0001, spike = NO-GO).

## Context

ADR 0001's spike proved empirically that macOS pf `rdr` does **not** capture
locally-originated traffic (exit 4). The DNS/SNI proxy decision logic remains in
the repository and is unit-covered, but pf cannot feed it the OS's traffic. We
need a different interception primitive.

On macOS, transparently intercepting **locally-originated** traffic is possible via:

| Primitive | Captures local traffic? | Ceremony |
|---|---|---|
| pf `rdr` | **No** (ADR 0001) | root only |
| **raw utun** (PF_SYSTEM + `com.apple.net.utun_control`) | **Yes** (routing-based) | **root only — no Developer ID / entitlement** |
| `NEPacketTunnelProvider` (NE) | Yes | Developer ID + entitlement + system-ext approval |
| `NETransparentProxyProvider` (NE) | Yes | Developer ID + entitlement + system-ext approval |

## Decision

**Pivot to a raw utun** created via `PF_SYSTEM`/`SYSPROTO_CONTROL` (as
wireguard-go / tun2socks do). It captures local traffic where pf failed, and —
critically for this project's "自己用，不需要审核" constraint — needs **only
root**, not the Apple signing/entitlement ceremony that NE requires.

If the TUN spike is NO-GO (modern macOS blocking raw utun), fall back to
`NETransparentProxyProvider` (accepting the Developer ID + entitlement cost).

## Consequences / implementation

- **Added:** `TunDevice`, `RouteController`, and `TunEngine`.
- **Route model:** while off-intranet, accumulated whitelist-derived CIDRs are
  routed into the utun. While on-intranet or paused, those routes are removed.
- **Packet response model:** `TunEngine` reads routed IP packets and calls
  `Netstack` to return IPv4 TCP RST for SYN packets. If routed DNS/UDP/53
  queries match the whitelist, `Netstack` returns NXDOMAIN.
- **Reused:** `DrawbridgeCore` remains the source of config validation, domain
  matching, intranet state, parsing, and packet construction logic.
- **No longer active:** `PFController`, `PFRuleRenderer`, `CPFShim`, pf
  `DIOCNATLOOK`, and pf loop-prevention rules are not part of the active daemon
  enforcement path.

## Current scope

The implemented and verified scope is IP-layer blocking. It catches direct-IP,
cached-IP, and DoH-resolved connections once the destination IP is in the
accumulated prefix set. It does not yet provide SNI-precision for shared-IP/CDN
first-contact cases. That enhancement would require a relay-capable TUN
netstack and should be handled as a separate design/implementation step.
