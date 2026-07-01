# ADR 0002 — Interception primitive: pivot from pf to TUN

**Status:** **ACCEPTED + IMPLEMENTED + VERIFIED LIVE** (2026-07-01). TUN spike =
GO; `scripts/finish-tun.sh` = PASS (whitelisted domain blocked, control reachable
on the live system). See `docs/acceptance-log.md`. SNI-precision relay remains
optional future work.
**Date:** 2026-07-01
**Supersedes:** the pf-rdr interception mechanism (ADR 0001, spike = NO-GO).

## Context

ADR 0001's spike proved empirically that macOS pf `rdr` does **not** capture
locally-originated traffic (exit 4). The proxies' decision logic (DNS NXDOMAIN,
SNI drop/relay) is implemented and unit-verified (69 tests), but pf cannot feed
them the OS's traffic. We need a different interception primitive.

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

## Consequences / plan (if spike = GO)

- **New:** a `TunDevice` (utun fd), route management (send whitelist-relevant
  traffic — or all traffic while off-intranet — into the utun), and a **userspace
  netstack** that terminates TCP/UDP so we can read SNI / DNS. This is the
  complexity pf was chosen to avoid; it is now unavoidable for local interception.
  Netstack options: (a) minimal hand-rolled TCP/DNS termination for just :443/:53;
  (b) integrate an existing C netstack (lwIP / hev-socks5-tunnel) and bridge to
  our proxies; (c) a Go gVisor-netstack helper. Decide during the build spike.
- **Reused as-is:** `DrawbridgeCore` (matcher, policy engine, DNS/SNI parsers,
  IP accumulation, state machine, config) and the `DNSProxy` / `SNIProxy` policy
  bodies — the netstack hands them terminated connections + original dst, exactly
  what the injectable `resolveOriginalDst` seam already models.
- **Dropped:** `PFController`, `PFRuleRenderer`, `CPFShim`, the pf spike, the
  source-port loop-prevention (ADR 0001 Option A) — all pf-specific.
- **DIOCNATLOOK** original-dst recovery is replaced by the netstack, which knows
  each terminated connection's destination directly.

## Open (spike answers)

Does a raw utun capture locally-originated traffic on this macOS 15 machine
(`spike/run-tun-spike.sh` → GO)? If yes, proceed to the netstack build plan
(a new Plan doc). If no, revert to NE.
