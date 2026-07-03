# Code Review Guide

What reviewers (human or AI) should check on every change to Drawbridge. The project's prime directive is **fail-closed**: when in doubt, Drawbridge must block, never silently allow.

## Invariants that must survive every change

1. **Fail-closed state transitions.** Any probe-round failure must drop the daemon to `offIntranet` immediately; returning to `onIntranet` requires `successThreshold` consecutive successes. A change that makes the "allow" direction easier than the "block" direction is a bug.
2. **Transparency on intranet.** When on-intranet (or paused), every route Drawbridge added must be removed. Leaked routes after state changes, config reloads, or daemon restarts are correctness bugs, not cleanups.
3. **Scope of interception.** Only prefixes derived from the block list may be routed into the TUN. Nothing may widen interception to unrelated traffic.
4. **No silent forwarding.** `TunEngine` answers (RST / NXDOMAIN) or drops. Adding a forwarding/relay path requires an ADR, not just code.

## Packet-layer changes (`DrawbridgeCore` netstack)

- Header lengths, options, and checksums verified with unit tests — including odd-length payloads and IPv4 options.
- Parsers must be total: malformed input returns `nil`/error, never crashes or over-reads. Add a malformed-input test for every new parse path.
- Any new response builder needs a round-trip test (build → parse).

## Daemon changes (`DrawbridgeDaemon`)

- The daemon runs as root: treat every XPC entry point as untrusted input. Client code-signing verification must not be weakened (see `XPCService`; the DEBUG-permissive check is a known gap — don't extend it).
- Side effects (routes, sockets, files) belong in daemon components; decision logic belongs in `DrawbridgeCore` where it's unit-testable. Push logic down before adding daemon tests.
- Config hot-apply: a config change must fully reconcile (routes, accumulator, prober) without a restart.

## Tests & acceptance

- `swift test` must pass without root and without network assumptions beyond localhost.
- Changes to interception behavior need a live acceptance run on a real Mac (`sudo bash scripts/finish-tun.sh`) with the result noted in `docs/acceptance-log.md`.

## Docs

- Behavior changes update `docs/DESIGN.md`; architectural pivots get an ADR in `docs/adr/`.
- Do not document aspirations as capabilities: SNI precision and IPv6 responses are future work until verified live.

## Known dead code

The pf path (`PFController`, `PFRuleRenderer`, `CPFShim`, `spike/run-spike.sh`) is retained as history of the NO-GO decision (ADR 0001/0002). Reject changes that build new features on it.
