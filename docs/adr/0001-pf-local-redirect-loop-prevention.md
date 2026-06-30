# ADR 0001 — pf local-redirect loop-prevention (and the NE fallback)

**Status:** Option A **implemented** as the default pure-pf path; the A-vs-B
choice remains gated on the root spike (`spike/run-spike.sh`).
**Date:** 2026-07-01

## Context

Drawbridge intercepts locally-originated TCP :443 / :53 by redirecting it with a
pf `rdr` rule to local proxies, recovering the original destination via
`DIOCNATLOOK`. The proxies then **relay** allowed traffic to the real server.

Two facts collide:

1. **macOS pf forbids a `user` clause on `rdr`/nat rules** (confirmed via
   `pfctl -n -f`; only valid on filter rules). So we cannot say "redirect
   everything except the daemon's own uid" at the rdr layer.
2. **pf evaluates translation (rdr/nat) BEFORE filtering.** A filter rule with
   `user <daemon>` therefore cannot exempt the daemon from rdr — by the time
   filtering runs, the packet is already translated.

Consequently the daemon's own relay (`proxy → realserver:443`) is, at the IP
layer, **indistinguishable** from a user app's connection (`app → realserver:443`):
same source host, same destination, same port. With pure rdr the relay is
re-redirected into the proxy → **infinite loop**. The DNS path has the same
problem (`proxy → upstream:53`).

## Options

### A. Source-port exemption (pure pf, keeps the architecture)
The proxy `bind()`s every relay/forward socket to a reserved local source-port
range R before `connect()`, and we add `no rdr proto tcp from any port R to any`
(rdr **can** match source port). Breaks the loop without `user`.
- **Cost:** macOS ephemeral ports (49152–65535) can overlap R, so a user app that
  happens to pick a port in R would be wrongly exempted → a small, bounded leak.
  Mitigate by choosing a narrow R and (optionally) shrinking the ephemeral range
  via `sysctl net.inet.ip.portrange.*`. Weakens the strict no-leak posture.

### B. Pivot to `NETransparentProxyProvider` (the design's documented fallback)
The NetworkExtension framework hands the provider each flow with its original
destination, and the provider's own relay sockets are **not** re-intercepted —
the loop problem disappears by construction; ECH/QUIC handling also improves.
- **Cost:** exactly what we rejected during design — a paid Apple Developer
  account, Developer ID signing, the `networkextension` entitlement (the
  content-filter/transparent-proxy capability), and a System Extension approval.

### C. Abandon transparent relay; block-only (no relay loop at all)
Don't relay. For whitelist matches drop; for everything else, instead of relaying
through the proxy, **don't rdr it in the first place** — but that requires
distinguishing whitelist-bound traffic at the rdr layer, which needs the domain
(unavailable at L3) — so this collapses back to IP-only blocking (the pre-SNI
design) and loses ECH/SNI precision.

## Decision

**Deferred to the spike.** `spike/run-spike.sh` first answers the prerequisite
question — *does macOS pf redirect locally-originated traffic to a local
listener at all?*

- **Spike = NO-GO** → pf can't do local redirect → **Option B** (NE) is forced,
  regardless of the loop question.
- **Spike = GO** → choose between **A** (accept a bounded source-port leak, stay
  pure-pf, no Apple credentials) and **B** (strict no-leak, but pay the Apple
  entitlement/signing cost). Given the project's stated **"拦死不漏 ≫ 可用性"**
  priority, B is favored *if* the user is willing to obtain a Developer ID;
  otherwise A is the pragmatic pure-pf path with a documented residual leak.

## Consequences

- `PFRuleRenderer` is the single owner of the rdr ruleset; whichever option wins,
  the exemption rule(s) land there and the renderer tests are updated.
- This ADR records why the daemon currently has *no* loop-prevention rule: it is
  intentionally blank pending the spike, and the daemon must not be run as a
  system-wide interceptor until this is resolved (it would loop its own DNS).
