# Drawbridge TUN Integration Implementation Plan (Plan 5)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.
>
> **GATE:** This plan is only valid if `spike/run-tun-spike.sh` returns **GO**
> (raw utun captures locally-originated traffic). If NO-GO, use the NE plan
> instead. See ADR 0002.

**Goal:** Wire a raw utun interceptor to the already-implemented decision logic
(`DrawbridgeCore` policy engine + parsers + packet-layer netstack) so that,
while off-intranet, whitelisted domains are blocked and everything else passes —
verified end-to-end on the live system.

**Architecture:** A root daemon creates a utun (PF_SYSTEM, no NetworkExtension),
installs routes that pull traffic into it while off-intranet, reads IP packets,
and drives them through the netstack: DNS is fully handled at the packet layer
(`Netstack.dnsBlockResponseV4` — done); TCP is terminated to read the SNI and
then dropped (RST) or relayed to the real upstream. Reuses `DrawbridgeCore`
wholesale; replaces the abandoned pf pieces.

**Tech Stack:** Swift, Darwin PF_SYSTEM/utun, POSIX sockets, GCD. Netstack: see
Task 1 decision.

## Global Constraints

- macOS 13+; runs as **root** (utun + route management). No Developer ID / NE
  entitlement required (the reason TUN was chosen over NE after pf's NO-GO).
- **No new decision logic** — all verdicts come from `DrawbridgeCore`
  (`PolicyEngine`, `SNIParser`, `DNSMessage`, `Netstack.*`, `DomainMatcher`).
- Off-intranet only: on-intranet, tear down routes/utun so behavior is identical
  to not-installed (the intranet state machine already drives this).
- Fail-closed and self-restoring: on exit/crash, routes are removed so the
  machine's networking returns to normal (no black-hole).

---

## Task 1: Netstack approach decision + build spike  `[ROOT]`

**The one genuinely-open design decision** (deferred here per the pf-lesson): how
to terminate TCP in userspace to read the SNI.

- [ ] **Step 1: Evaluate options and decide.**
  - **(a) Integrate lwIP-based tun2socks** (e.g. `hev-socks5-tunnel` / badvpn):
    mature C TCP/IP stack; terminates TCP/UDP and forwards to a local proxy.
    Wrap as a C target (like `CPFShim`) or run as a helper; point it at the
    existing `SNIProxy`/`DNSProxy` (transparent, original-dst known to the stack).
    **Lowest correctness risk; recommended.**
  - **(b) Hand-rolled minimal TCP accept-peek-relay** using the netstack builders
    already implemented (`synAckResponseV4`, `rstResponseV4`, checksums). Only
    viable because our need is narrow (accept SYN → ACK data until ClientHello →
    verdict → splice to an upstream socket). **Least dependencies, highest risk**
    (seq/ack, retransmit, teardown edge cases).
  - **(c) gVisor netstack** (Go helper): what Clash/sing-box use; heavy for a
    Swift project.
- [ ] **Step 2: Build-spike the chosen stack** — smallest possible: route one TCP
  connection into the utun, terminate it, print the peer + first bytes
  (ClientHello). Confirms the stack works against a live utun before full wiring.
- [ ] **Step 3: Record the decision in ADR 0003.**

---

## Task 2: TunDevice (utun create + read/write)  `[ROOT]` + `[UNIT]`

**Files:** `Sources/DrawbridgeDaemon/TunDevice.swift`

**Interfaces:**
- `final class TunDevice { init?(); var name: String { get }; func read() -> [UInt8]?; func write(_ ipPacket: [UInt8]); func close() }`
- Mirrors the proven `spike/utun_spike.c`: `socket(PF_SYSTEM,…)` +
  `com.apple.net.utun_control`; strips/prepends the 4-byte protocol-family header
  on read/write.

- [ ] **Step 1: Port the utun create/read/write from the C spike to Swift.** (The
  C spike already proved the syscalls; this is a mechanical port.)
- [ ] **Step 2: `[UNIT]`** unit-test the 4-byte AF-header framing (prepend on
  write / strip on read) with crafted buffers — pure, no root.
- [ ] **Step 3: `[ROOT]`** manual: create a TunDevice, `ifconfig` it up, confirm
  `read()` returns a packet when a route points at it (reuses the spike setup).
- [ ] **Step 4: Commit.**

---

## Task 3: RouteController (pull traffic in / restore)  `[ROOT]`

**Files:** `Sources/DrawbridgeDaemon/RouteController.swift`

**Interfaces:**
- `final class RouteController { init(utun: String); func startBlocking(); func stop() }`
- `startBlocking()` adds routes that pull the relevant traffic into the utun while
  off-intranet (either split routes `0/1` + `128/1`, or scoped routes for the
  accumulated whitelist IPs — decide with Task 1's stack, since DNS interception
  needs :53 routed too). `stop()` removes them (self-restoring).

- [ ] **Step 1: Implement route add/remove via `route`/`ifconfig` (Process).**
- [ ] **Step 2: `[ROOT]`** verify: off-intranet routes present, `stop()` restores
  full connectivity; confirm no black-hole on daemon exit.
- [ ] **Step 3: Commit.**

---

## Task 4: DNS path over the utun (reuse packet-layer netstack)  `[ROOT]`

**Files:** `Sources/DrawbridgeDaemon/TunEngine.swift` (DNS portion)

**Interfaces:**
- The engine's read loop: for each IP packet, if it's UDP/53, call
  `Netstack.dnsBlockResponseV4(packet:blocking:matcher:)`; if non-nil, `write()`
  it back into the utun (NXDOMAIN); else forward the query to the real upstream
  and inject the reply. **`dnsBlockResponseV4` is already implemented + tested.**

- [ ] **Step 1: Wire the read loop → `dnsBlockResponseV4` → write-back.**
- [ ] **Step 2: `[ROOT]`** off-intranet, `dig wiki.<whitelist>` returns NXDOMAIN
  via the utun; `dig example.org` still resolves (forwarded).
- [ ] **Step 3: Commit.**

---

## Task 5: TCP path (terminate → SNI verdict → relay/drop)  `[ROOT]`

**Files:** `Sources/DrawbridgeDaemon/TunEngine.swift` (TCP portion), per Task 1's stack.

**Interfaces:**
- New TCP connections are terminated by the chosen stack; the engine reads the
  ClientHello, calls `PolicyEngine.tlsVerdict` (via the existing `SNIProxy`
  logic / `SNIParser`), then: **drop** → `Netstack.rstResponseV4` (or stack
  close); **relay** → connect to the original dst (known to the stack) and splice.

- [ ] **Step 1: Wire terminated TCP flows → `SNIParser` → `PolicyEngine.tlsVerdict`.**
- [ ] **Step 2: drop path → RST/close; relay path → upstream socket + splice.**
- [ ] **Step 3: `[ROOT]`** off-intranet, `curl https://<whitelist>` fails fast;
  `curl https://example.org` works (relayed); direct-IP + DoH to a whitelist IP
  are caught (routed into the utun regardless of how the IP was obtained).
- [ ] **Step 4: Commit.**

---

## Task 6: Wire into DaemonController + live acceptance  `[ROOT]`

**Files:** modify `Sources/DrawbridgeDaemon/DaemonController.swift`

- [ ] **Step 1:** replace the `PFController` calls with `TunDevice` + `RouteController`
  + `TunEngine`, driven by the existing `IntranetStateMachine` transitions
  (off-intranet → start; on-intranet → stop). Reuse `IPAccumulator`, config, XPC,
  captive-portal, status — all unchanged.
- [ ] **Step 2: `[ROOT]`** full end-to-end acceptance (a `scripts/finish-tun.sh`
  analogous to `finish.sh`): off-intranet whitelisted domain blocked, control
  domain works, on/off-intranet transitions, crash → routes restored. **This is
  the `完全实现` gate.**
- [ ] **Step 3: Commit the acceptance log.**

---

## Self-Review (against ADR 0002 + reused assets)

- utun capture (pf's failure) → Tasks 2-3 (gated on TUN spike GO) ✅
- No NE/Developer ID → raw utun (Task 2) ✅
- DNS block → `dnsBlockResponseV4` reused (Task 4), already tested ✅
- SNI drop/relay → `SNIParser`/`PolicyEngine`/`SNIProxy` reused (Task 5) ✅
- DoH/direct-IP caught → routing pulls all relevant traffic into the utun (Task 3/5) ✅
- On/off-intranet, captive portal, config, XPC, accumulation → reused from Plan 3 ✅
- **Open decision:** netstack stack (Task 1) — recommended: integrate lwIP tun2socks.
- **Dropped:** `PFController`, `PFRuleRenderer`, `CPFShim`, pf spike, relay
  source-port exemption (all pf-specific).
```
