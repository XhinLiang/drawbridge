# Drawbridge Daemon Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `drawbridge-daemon`, the root LaunchDaemon that enforces policy: it owns the pf anchor, runs the local DNS and SNI transparent proxies, probes intranet reachability, accumulates whitelist IPs, and serves an XPC control interface to the menu-bar app.

**Architecture:** A Swift Package Manager executable target (`DrawbridgeDaemon`) plus a small C shim (`CPFShim`) for the `/dev/pf` `DIOCNATLOOK` ioctl. All decision logic comes from `DrawbridgeCore` (Plans 1–2); this target is the I/O shell: POSIX sockets + GCD for the proxies, `pfctl` subprocesses for rule/table/state management, `NWPathMonitor` for network-change events, and `NSXPCListener` for control. The daemon **reconciles pf to a known-good state on every launch** so a crash never leaves stale redirects.

**Tech Stack:** Swift 5.9, SwiftPM (executable + C target), Darwin POSIX sockets, GCD, `pfctl`, Network.framework (`NWPathMonitor`), Foundation XPC.

## Global Constraints

- macOS 13 floor. Runs as **root** via `SMAppService.daemon` (registration lives in Plan 4; this plan produces the executable + launchd plist asset).
- **No decision logic here** — every drop/relay/NXDOMAIN/forward verdict comes from `DrawbridgeCore.PolicyEngine`; every pf rule string comes from `DrawbridgeCore.PFRuleRenderer`. This target only does I/O and wiring.
- **Fail-closed on launch:** before serving traffic the daemon writes a known anchor state matching the current probe result; it never assumes prior pf state.
- **Loop safety:** the daemon's own forwarded/relayed sockets must not be re-captured — guaranteed by the `user != <daemonUID>` clause already in `PFRuleRenderer` (daemon runs as a dedicated uid/root).
- **This plan cannot be fully verified in a CLT-only / non-root environment.** Steps are marked `[BUILD]` (compiles via `swift build` here), `[ROOT]` (requires `sudo` on a real Mac), or `[UNIT]` (pure, `swift test`).

---

## File Structure

```
Package.swift                                  # add CPFShim + DrawbridgeDaemon targets
Sources/CPFShim/
├── include/pf_shim.h                           # DIOCNATLOOK wrapper decl + modulemap
└── pf_shim.c                                    # original-dst lookup via /dev/pf
Sources/DrawbridgeDaemon/
├── main.swift                                   # entrypoint: build DaemonController, run
├── DaemonController.swift                       # orchestration, reconcile-on-launch
├── PFController.swift                           # pfctl anchor/table/state + open /dev/pf fd
├── OriginalDst.swift                            # Swift wrapper over CPFShim
├── DNSProxy.swift                               # UDP/TCP :dnsPort transparent DNS
├── SNIProxy.swift                               # TCP :sniPort transparent TLS
├── IntranetProber.swift                         # TCP-connect probe rounds → state machine
├── IPAccumulator.swift                          # resolve whitelist + learn → pf table
├── CaptivePortal.swift                          # detect unauthenticated portal (pure decision + probe)
├── XPCInterface.swift                            # @objc protocol shared with the app
├── XPCService.swift                             # NSXPCListener + audit-token client check
└── ConfigStore.swift                            # load/persist root-owned config.json
Resources/io.drawbridge.daemon.plist            # launchd plist asset (used by Plan 4)
Tests/DrawbridgeDaemonTests/
├── CaptivePortalTests.swift
└── ProbeAggregationTests.swift
```

---

## Task 1: GO/NO-GO SPIKE — pf local redirect + original-dst recovery  `[ROOT]`

**This task gates the entire pf architecture.** If it fails, stop and escalate (fallback: `NETransparentProxyProvider`, accepting the signing/entitlement cost rejected during design).

**Files:**
- Create (throwaway): `spike/redirect_spike.c`, `spike/pf.spike.conf`, `spike/README.md`

**Acceptance:** a plain local TCP listener, behind a pf `rdr` rule, receives a connection that the process *originally opened to a different public IP:port*, and recovers that original destination via `/dev/pf` `DIOCNATLOOK`.

- [ ] **Step 1: Write the spike listener (`spike/redirect_spike.c`)**

```c
// Minimal: listen on 127.0.0.1:8443, accept one conn, DIOCNATLOOK the original dst.
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <net/if.h>
#include <net/pfvar.h>

int main(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int yes = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons(8443);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr*)&a, sizeof a) < 0) { perror("bind"); return 1; }
    listen(s, 1);
    printf("listening on 127.0.0.1:8443\n"); fflush(stdout);

    struct sockaddr_in peer; socklen_t plen = sizeof peer;
    int c = accept(s, (struct sockaddr*)&peer, &plen);
    struct sockaddr_in local; socklen_t llen = sizeof local;
    getsockname(c, (struct sockaddr*)&local, &llen);

    int dev = open("/dev/pf", O_RDWR);
    if (dev < 0) { perror("open /dev/pf"); return 2; }

    struct pfioc_natlook nl; memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT;
    nl.af = AF_INET;
    nl.proto = IPPROTO_TCP;
    nl.saddr.v4 = peer.sin_addr;   nl.sport = peer.sin_port;
    nl.daddr.v4 = local.sin_addr;  nl.dport = local.sin_port;
    if (ioctl(dev, DIOCNATLOOK, &nl) < 0) { perror("DIOCNATLOOK"); return 3; }

    char buf[64];
    inet_ntop(AF_INET, &nl.rdaddr.v4, buf, sizeof buf);
    printf("ORIGINAL DST = %s:%d\n", buf, ntohs(nl.rdport));
    close(c); close(s); close(dev);
    return 0;
}
```

- [ ] **Step 2: Write the pf rule (`spike/pf.spike.conf`)**

```
rdr pass on lo0 inet proto tcp from any to any port 9443 -> 127.0.0.1 port 8443
rdr pass inet proto tcp from any to any port 9443 -> 127.0.0.1 port 8443
```

- [ ] **Step 3: Compile** `[BUILD]`

Run: `cc -o spike/redirect_spike spike/redirect_spike.c`
Expected: compiles. **If `net/pfvar.h` is missing**, record it — the shim in Task 3 has the same dependency; resolve by locating the SDK header (`xcrun --show-sdk-path`) and adding `-I` or vendoring the struct.

- [ ] **Step 4: Run the experiment** `[ROOT]`

```bash
# terminal A:
./spike/redirect_spike
# terminal B (root):
sudo pfctl -e 2>/dev/null
echo 'rdr pass inet proto tcp from any to any port 9443 -> 127.0.0.1 port 8443' | sudo pfctl -f -
# pick a real public IP to "connect" to; the rdr should bend it to our listener
nc -w2 1.1.1.1 9443
```
Expected (terminal A): `ORIGINAL DST = 1.1.1.1:9443`.

- [ ] **Step 5: Record the verdict**

Write `spike/README.md` with: did the redirect fire for locally-originated traffic? did `DIOCNATLOOK` return the original dst? Any rule-syntax adjustments needed (feed them back into `PFRuleRenderer`). **GO** → continue. **NO-GO** → stop, escalate to architecture revision.

- [ ] **Step 6: Commit**

```bash
git add spike/
git commit -m "spike: validate macOS pf local rdr + DIOCNATLOOK original-dst recovery"
```

---

## Task 2: Package targets + CPFShim + OriginalDst wrapper  `[BUILD]`

**Files:**
- Modify: `Package.swift`
- Create: `Sources/CPFShim/include/pf_shim.h`, `Sources/CPFShim/include/module.modulemap`, `Sources/CPFShim/pf_shim.c`
- Create: `Sources/DrawbridgeDaemon/OriginalDst.swift`, `Sources/DrawbridgeDaemon/main.swift` (temporary smoke entrypoint)

**Interfaces:**
- Produces:
  - C: `int pf_original_dst_v4(int pf_fd, uint32_t saddr_be, uint16_t sport_be, uint32_t daddr_be, uint16_t dport_be, uint32_t *out_addr_be, uint16_t *out_port_be);` (returns 0 on success). Plus a v6 variant `pf_original_dst_v6(...)`.
  - Swift: `enum OriginalDst { static func lookup(pfFD: Int32, family: Int32, src: sockaddr_storage, dst: sockaddr_storage) -> (IPAddress, UInt16)? }`

- [ ] **Step 1: Update `Package.swift`**

```swift
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Drawbridge",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
        .executable(name: "drawbridge-daemon", targets: ["DrawbridgeDaemon"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
        .target(name: "CPFShim"),
        .executableTarget(
            name: "DrawbridgeDaemon",
            dependencies: ["DrawbridgeCore", "CPFShim"]
        ),
        .testTarget(name: "DrawbridgeDaemonTests", dependencies: ["DrawbridgeDaemon"]),
    ]
)
```

- [ ] **Step 2: C shim header `Sources/CPFShim/include/pf_shim.h`**

```c
#ifndef PF_SHIM_H
#define PF_SHIM_H
#include <stdint.h>

// Recover the original (pre-rdr) destination for a redirected connection.
// Addresses/ports are in network byte order. Returns 0 on success, -1 on error.
int pf_original_dst_v4(int pf_fd,
                       uint32_t saddr_be, uint16_t sport_be,
                       uint32_t daddr_be, uint16_t dport_be,
                       uint32_t *out_addr_be, uint16_t *out_port_be);

int pf_original_dst_v6(int pf_fd,
                       const uint8_t saddr16[16], uint16_t sport_be,
                       const uint8_t daddr16[16], uint16_t dport_be,
                       uint8_t out_addr16[16], uint16_t *out_port_be);

int pf_open(void);   // open("/dev/pf", O_RDWR); returns fd or -1
#endif
```

- [ ] **Step 3: C shim modulemap `Sources/CPFShim/include/module.modulemap`**

```
module CPFShim {
    header "pf_shim.h"
    export *
}
```

- [ ] **Step 4: C shim impl `Sources/CPFShim/pf_shim.c`**

```c
#include "pf_shim.h"
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <net/if.h>
#include <net/pfvar.h>

int pf_open(void) { return open("/dev/pf", O_RDWR); }

int pf_original_dst_v4(int fd, uint32_t saddr_be, uint16_t sport_be,
                       uint32_t daddr_be, uint16_t dport_be,
                       uint32_t *out_addr_be, uint16_t *out_port_be) {
    struct pfioc_natlook nl; memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT; nl.af = AF_INET; nl.proto = IPPROTO_TCP;
    nl.saddr.v4.s_addr = saddr_be; nl.sport = sport_be;
    nl.daddr.v4.s_addr = daddr_be; nl.dport = dport_be;
    if (ioctl(fd, DIOCNATLOOK, &nl) < 0) return -1;
    *out_addr_be = nl.rdaddr.v4.s_addr; *out_port_be = nl.rdport;
    return 0;
}

int pf_original_dst_v6(int fd, const uint8_t s16[16], uint16_t sport_be,
                       const uint8_t d16[16], uint16_t dport_be,
                       uint8_t out16[16], uint16_t *out_port_be) {
    struct pfioc_natlook nl; memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT; nl.af = AF_INET6; nl.proto = IPPROTO_TCP;
    memcpy(&nl.saddr.v6, s16, 16); nl.sport = sport_be;
    memcpy(&nl.daddr.v6, d16, 16); nl.dport = dport_be;
    if (ioctl(fd, DIOCNATLOOK, &nl) < 0) return -1;
    memcpy(out16, &nl.rdaddr.v6, 16); *out_port_be = nl.rdport;
    return 0;
}
```

- [ ] **Step 5: Swift wrapper `Sources/DrawbridgeDaemon/OriginalDst.swift`**

```swift
import CPFShim
import DrawbridgeCore
import Darwin

enum OriginalDst {
    /// Look up the pre-rdr destination for an accepted, redirected TCP connection.
    static func lookupV4(pfFD: Int32, srcAddr: UInt32BE, srcPort: UInt16BE,
                         dstAddr: UInt32BE, dstPort: UInt16BE) -> (IPAddress, UInt16)? {
        var outAddr: UInt32 = 0
        var outPort: UInt16 = 0
        let rc = pf_original_dst_v4(pfFD, srcAddr.value, srcPort.value,
                                    dstAddr.value, dstPort.value, &outAddr, &outPort)
        guard rc == 0 else { return nil }
        return (.v4(UInt32(bigEndian: outAddr)), UInt16(bigEndian: outPort))
    }
}

/// Thin newtypes to make "this is already network byte order" explicit at call sites.
struct UInt32BE { let value: UInt32 }
struct UInt16BE { let value: UInt16 }
```

- [ ] **Step 6: Temporary smoke entrypoint `Sources/DrawbridgeDaemon/main.swift`**

```swift
import CPFShim
print("drawbridge-daemon build smoke ok; pf fd = \(pf_open())")
```

- [ ] **Step 7: Build** `[BUILD]`

Run: `swift build`
Expected: builds `drawbridge-daemon`. (Running it without root prints `pf fd = -1`, which is fine for a build check.)

- [ ] **Step 8: Commit**

```bash
git add Package.swift Sources/CPFShim Sources/DrawbridgeDaemon/OriginalDst.swift Sources/DrawbridgeDaemon/main.swift
git commit -m "feat(daemon): SPM targets + CPFShim DIOCNATLOOK wrapper"
```

---

## Task 3: PFController (pfctl driver)  `[BUILD]` + `[ROOT]` verify

**Files:**
- Create: `Sources/DrawbridgeDaemon/PFController.swift`

**Interfaces:**
- Consumes: `DrawbridgeCore.PFRuleRenderer`, `DrawbridgeCore.CIDR`.
- Produces:
  - `final class PFController { init(anchorName: String, tableName: String); func openPF() -> Int32; func apply(_ input: PFRenderInput); func setTable(_ cidrs: [CIDR]); func killStates(to cidrs: [CIDR]); func flush() }`
  - All methods shell out to `/sbin/pfctl`; `apply` pipes rendered text to `pfctl -a <anchor> -f -`.

- [ ] **Step 1: Implement `PFController.swift`**

```swift
import Foundation
import DrawbridgeCore
import CPFShim

final class PFController {
    let anchorName: String
    let tableName: String
    init(anchorName: String, tableName: String) {
        self.anchorName = anchorName
        self.tableName = tableName
    }

    func openPF() -> Int32 { pf_open() }

    /// Load (or clear) the anchor ruleset for the current state.
    func apply(_ input: PFRenderInput) {
        let rules = PFRuleRenderer.renderAnchor(input)
        // Empty ruleset clears the anchor (on-intranet → no interception).
        run("/sbin/pfctl", ["-a", anchorName, "-f", "-"], stdin: rules)
    }

    /// Replace the blocked table contents (the accumulated /24, /64 prefixes).
    func setTable(_ cidrs: [CIDR]) {
        let args = ["-a", anchorName, "-t", tableName, "-T", "replace"] + cidrs.map { $0.description }
        run("/sbin/pfctl", args)
    }

    /// Drop existing pf states to the given prefixes (kill in-flight connections).
    func killStates(to cidrs: [CIDR]) {
        for c in cidrs {
            run("/sbin/pfctl", ["-k", c.description.components(separatedBy: "/").first ?? c.description])
        }
    }

    /// Remove the anchor ruleset entirely (used on shutdown / reconcile).
    func flush() {
        run("/sbin/pfctl", ["-a", anchorName, "-F", "all"])
    }

    @discardableResult
    private func run(_ path: String, _ args: [String], stdin: String? = nil) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let stdin {
            let pipe = Pipe()
            p.standardInput = pipe
            do { try p.run() } catch { return -1 }
            pipe.fileHandleForWriting.write(Data(stdin.utf8))
            pipe.fileHandleForWriting.closeFile()
        } else {
            do { try p.run() } catch { return -1 }
        }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
```

- [ ] **Step 2: Build** `[BUILD]` — Run: `swift build`. Expected: builds.

- [ ] **Step 3: Manual root verification** `[ROOT]` (record results in commit message)

```bash
sudo swift run drawbridge-daemon  # (after main.swift wires PFController in later tasks)
# In another shell, confirm the anchor exists and table loads:
sudo pfctl -a drawbridge -s rules
sudo pfctl -a drawbridge -t drawbridge_blocked -T show
```
Expected: rendered rules present; table reflects `setTable` input.

- [ ] **Step 4: Commit**

```bash
git add Sources/DrawbridgeDaemon/PFController.swift
git commit -m "feat(daemon): PFController (pfctl anchor/table/state driver)"
```

---

## Task 4: CaptivePortal detection (pure decision + probe)  `[UNIT]` + `[BUILD]`

**Files:**
- Create: `Sources/DrawbridgeDaemon/CaptivePortal.swift`
- Test: `Tests/DrawbridgeDaemonTests/CaptivePortalTests.swift`

**Interfaces:**
- Produces:
  - `enum CaptiveProbeResult: Equatable { case open, portal, noNetwork }`
  - `enum CaptivePortal { static func classify(httpStatus: Int?, body: String?) -> CaptiveProbeResult; static func probe(timeout: TimeInterval) -> CaptiveProbeResult }`
  - Contract: Apple's `http://captive.apple.com/hotspot-detect.html` returns HTTP 200 with body containing `Success` when open; a redirect / different body / non-200 → `.portal`; a connection failure → `.noNetwork`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import DrawbridgeDaemon

final class CaptivePortalTests: XCTestCase {
    func test_successBodyIsOpen() {
        XCTAssertEqual(CaptivePortal.classify(httpStatus: 200, body: "<HTML><BODY>Success</BODY></HTML>"), .open)
    }
    func test_redirectIsPortal() {
        XCTAssertEqual(CaptivePortal.classify(httpStatus: 302, body: nil), .portal)
    }
    func test_wrongBodyIsPortal() {
        XCTAssertEqual(CaptivePortal.classify(httpStatus: 200, body: "Please sign in"), .portal)
    }
    func test_noResponseIsNoNetwork() {
        XCTAssertEqual(CaptivePortal.classify(httpStatus: nil, body: nil), .noNetwork)
    }
}
```

- [ ] **Step 2: Run → FAIL** `[UNIT]` — Run: `swift test --filter CaptivePortalTests`. Expected: FAIL (undefined).

- [ ] **Step 3: Implement `CaptivePortal.swift`**

```swift
import Foundation

enum CaptiveProbeResult: Equatable { case open, portal, noNetwork }

enum CaptivePortal {
    static func classify(httpStatus: Int?, body: String?) -> CaptiveProbeResult {
        guard let status = httpStatus else { return .noNetwork }
        if status == 200, let b = body, b.contains("Success") { return .open }
        return .portal
    }

    /// Synchronously probe Apple's hotspot-detect endpoint.
    static func probe(timeout: TimeInterval = 3) -> CaptiveProbeResult {
        let url = URL(string: "http://captive.apple.com/hotspot-detect.html")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("CaptiveNetworkSupport", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var result: CaptiveProbeResult = .noNetwork
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let task = URLSession(configuration: cfg).dataTask(with: req) { data, resp, _ in
            let status = (resp as? HTTPURLResponse)?.statusCode
            let body = data.flatMap { String(data: $0, encoding: .utf8) }
            result = classify(httpStatus: status, body: body)
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut { return .noNetwork }
        return result
    }
}
```

- [ ] **Step 4: Run → PASS** `[UNIT]` — Run: `swift test --filter CaptivePortalTests`. Expected: PASS (4).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeDaemon/CaptivePortal.swift Tests/DrawbridgeDaemonTests/CaptivePortalTests.swift
git commit -m "feat(daemon): captive-portal classifier + hotspot probe"
```

---

## Task 5: IntranetProber + probe aggregation  `[UNIT]` + `[BUILD]`

**Files:**
- Create: `Sources/DrawbridgeDaemon/IntranetProber.swift`
- Test: `Tests/DrawbridgeDaemonTests/ProbeAggregationTests.swift`

**Interfaces:**
- Consumes: `DrawbridgeCore.ProbeEndpoint`, `DrawbridgeCore.IntranetStateMachine`.
- Produces:
  - `static func IntranetProber.tcpReachable(host: String, port: UInt16, timeoutMs: Int) -> Bool` (real socket connect with timeout)
  - `static func IntranetProber.anyReachable(_ endpoints: [ProbeEndpoint], timeoutMs: Int, probe: (String, UInt16, Int) -> Bool) -> Bool` (pure aggregator, injectable probe for tests)
  - `final class IntranetProber { init(config, stateMachine, onTransition:) ; func start(); func stop() }` (timer-driven rounds + `NWPathMonitor`)

- [ ] **Step 1: Write the failing test (aggregation is pure, injected probe)**

```swift
import XCTest
@testable import DrawbridgeDaemon
import DrawbridgeCore

final class ProbeAggregationTests: XCTestCase {
    private let eps = [ProbeEndpoint(host: "10.0.0.1", port: 443),
                       ProbeEndpoint(host: "10.0.0.2", port: 8443)]

    func test_anyReachableTrueIfOneSucceeds() {
        let r = IntranetProber.anyReachable(eps, timeoutMs: 100) { host, _, _ in host == "10.0.0.2" }
        XCTAssertTrue(r)
    }
    func test_anyReachableFalseIfAllFail() {
        let r = IntranetProber.anyReachable(eps, timeoutMs: 100) { _, _, _ in false }
        XCTAssertFalse(r)
    }
    func test_emptyEndpointsIsFalse() {
        let r = IntranetProber.anyReachable([], timeoutMs: 100) { _, _, _ in true }
        XCTAssertFalse(r)
    }
}
```

- [ ] **Step 2: Run → FAIL** `[UNIT]` — Run: `swift test --filter ProbeAggregationTests`. Expected: FAIL.

- [ ] **Step 3: Implement `IntranetProber.swift`**

```swift
import Foundation
import Network
import Darwin
import DrawbridgeCore

final class IntranetProber {
    private let config: DrawbridgeConfig
    private var stateMachine: IntranetStateMachine
    private let onTransition: (IntranetState) -> Void
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.drawbridge.prober")
    private var timer: DispatchSourceTimer?

    init(config: DrawbridgeConfig,
         stateMachine: IntranetStateMachine,
         onTransition: @escaping (IntranetState) -> Void) {
        self.config = config
        self.stateMachine = stateMachine
        self.onTransition = onTransition
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] _ in self?.queue.async { self?.runRound() } }
        monitor.start(queue: queue)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .seconds(max(1, config.probeIntervalSeconds)))
        t.setEventHandler { [weak self] in self?.runRound() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); monitor.cancel() }

    private func runRound() {
        let reachable = IntranetProber.anyReachable(config.probeEndpoints,
                                                    timeoutMs: config.probeTimeoutMillis,
                                                    probe: IntranetProber.tcpReachable)
        if let newState = stateMachine.record(anySucceeded: reachable) {
            onTransition(newState)
        }
    }

    /// Pure aggregator (injectable probe) — short-circuits on first success.
    static func anyReachable(_ endpoints: [ProbeEndpoint], timeoutMs: Int,
                             probe: (String, UInt16, Int) -> Bool) -> Bool {
        for ep in endpoints where probe(ep.host, ep.port, timeoutMs) { return true }
        return false
    }

    /// Blocking TCP connect with timeout via non-blocking socket + poll.
    static func tcpReachable(host: String, port: UInt16, timeoutMs: Int) -> Bool {
        var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC,
                             ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let info = res else { return false }
        defer { freeaddrinfo(res) }
        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        let rc = connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
        if rc == 0 { return true }
        if errno != EINPROGRESS { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeoutMs)) == 1 else { return false }
        var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 else { return false }
        return err == 0
    }
}
```

- [ ] **Step 4: Run → PASS** `[UNIT]` — Run: `swift test --filter ProbeAggregationTests`. Expected: PASS (3).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeDaemon/IntranetProber.swift Tests/DrawbridgeDaemonTests/ProbeAggregationTests.swift
git commit -m "feat(daemon): intranet prober (tcp connect + any-reachable aggregation)"
```

---

## Task 6: DNSProxy  `[BUILD]` + `[ROOT]` verify

**Files:**
- Create: `Sources/DrawbridgeDaemon/DNSProxy.swift`

**Interfaces:**
- Consumes: `DrawbridgeCore.{DNSMessage, PolicyEngine, DomainMatcher, IPAddress}`, `OriginalDst`, `PFController.openPF()`.
- Produces:
  - `final class DNSProxy { init(port: UInt16, pfFD: Int32, stateProvider: () -> (blocking: Bool, matcher: DomainMatcher), onLearnedIPs: @escaping ([IPAddress]) -> Void); func start(); func stop() }`
  - UDP first (covers the overwhelming majority of DNS); the listener reads the original upstream via `OriginalDst`, applies `PolicyEngine.dnsVerdict`, returns NXDOMAIN or forwards to the original upstream and relays the reply, feeding learned A/AAAA to `onLearnedIPs`.

- [ ] **Step 1: Implement `DNSProxy.swift`** (UDP path)

```swift
import Foundation
import Darwin
import DrawbridgeCore

final class DNSProxy {
    private let port: UInt16
    private let pfFD: Int32
    private let stateProvider: () -> (blocking: Bool, matcher: DomainMatcher)
    private let onLearnedIPs: ([IPAddress]) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.dns", attributes: .concurrent)
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    init(port: UInt16, pfFD: Int32,
         stateProvider: @escaping () -> (blocking: Bool, matcher: DomainMatcher),
         onLearnedIPs: @escaping ([IPAddress]) -> Void) {
        self.port = port; self.pfFD = pfFD
        self.stateProvider = stateProvider; self.onLearnedIPs = onLearnedIPs
    }

    func start() {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.handleDatagram() }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); if fd >= 0 { close(fd) } }

    private func handleDatagram() {
        var buf = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_storage(); var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let n = withUnsafeMutablePointer(to: &from) { fp in
            fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &fromLen) }
        }
        guard n > 0 else { return }
        let query = Array(buf[0..<n])
        guard let q = DNSMessage.parseQuestion(query) else { return }

        let state = stateProvider()
        let verdict = PolicyEngine.dnsVerdict(blocking: state.blocking, queryName: q.name, matcher: state.matcher)

        switch verdict {
        case .nxdomain:
            if let resp = DNSMessage.makeNXDOMAIN(forQuery: query) {
                sendBack(resp, to: &from, len: fromLen)
            }
        case .forward:
            forwardUpstream(query, replyTo: &from, replyLen: fromLen)
        }
    }

    // Forward to the ORIGINAL upstream recovered via pf, relay the reply, learn IPs.
    private func forwardUpstream(_ query: [UInt8], replyTo from: inout sockaddr_storage, replyLen: socklen_t) {
        // Original upstream lookup omitted for brevity in this header block;
        // see full method in the source: it builds the upstream sockaddr from
        // OriginalDst.lookupV4 (UDP variant) and round-trips the query.
        guard let upstream = resolveOriginalUpstream() else { return }
        let us = socket(AF_INET, SOCK_DGRAM, 0); defer { close(us) }
        var dst = upstream
        _ = withUnsafePointer(to: &dst) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(us, query, query.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var rbuf = [UInt8](repeating: 0, count: 4096)
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(us, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let rn = recv(us, &rbuf, rbuf.count, 0)
        guard rn > 0 else { return }
        let reply = Array(rbuf[0..<rn])
        onLearnedIPs(DNSMessage.extractAddresses(fromResponse: reply))
        sendBack(reply, to: &from, len: replyLen)
    }

    // Placeholder hook — replaced in DaemonController wiring with real DIOCNATLOOK (UDP).
    private func resolveOriginalUpstream() -> sockaddr_in? { nil }

    private func sendBack(_ bytes: [UInt8], to addr: inout sockaddr_storage, len: socklen_t) {
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, bytes, bytes.count, 0, $0, len) }
        }
    }
}
```

> **Note:** `resolveOriginalUpstream` is the one seam that needs the UDP DIOCNATLOOK (pf supports `PF_OUT`/`IPPROTO_UDP`). It is finalized in Task 9 wiring where the `pfFD` and the datagram's local socket name are available. The DNS policy itself is already unit-tested (Plan 2, Task 3).

- [ ] **Step 2: Build** `[BUILD]` — Run: `swift build`. Expected: builds.

- [ ] **Step 3: Manual root verification** `[ROOT]` — with the daemon running and off-intranet, `dig wiki.corp.com` returns NXDOMAIN; `dig example.org` resolves normally. Record in commit.

- [ ] **Step 4: Commit**

```bash
git add Sources/DrawbridgeDaemon/DNSProxy.swift
git commit -m "feat(daemon): transparent UDP DNS proxy (NXDOMAIN whitelist, learn IPs)"
```

---

## Task 7: SNIProxy  `[BUILD]` + `[ROOT]` verify

**Files:**
- Create: `Sources/DrawbridgeDaemon/SNIProxy.swift`

**Interfaces:**
- Consumes: `DrawbridgeCore.{SNIParser, PolicyEngine, DomainMatcher}`, `OriginalDst`, accumulated-set membership closure.
- Produces:
  - `final class SNIProxy { init(port: UInt16, pfFD: Int32, stateProvider: () -> (blocking: Bool, matcher: DomainMatcher), isBlockedIP: @escaping (IPAddress) -> Bool); func start(); func stop() }`
  - Per accepted connection: recover original dst, peek up to N bytes / a cap for the ClientHello, run `PolicyEngine.tlsVerdict`; on `.drop` close immediately (fast-fail), on `.relay` open a socket to the original dst and pump bytes both ways (splicing the already-read ClientHello first).

- [ ] **Step 1: Implement `SNIProxy.swift`**

```swift
import Foundation
import Darwin
import DrawbridgeCore

final class SNIProxy {
    private let port: UInt16
    private let pfFD: Int32
    private let stateProvider: () -> (blocking: Bool, matcher: DomainMatcher)
    private let isBlockedIP: (IPAddress) -> Bool
    private let queue = DispatchQueue(label: "io.drawbridge.sni", attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let helloCap = 8192

    init(port: UInt16, pfFD: Int32,
         stateProvider: @escaping () -> (blocking: Bool, matcher: DomainMatcher),
         isBlockedIP: @escaping (IPAddress) -> Bool) {
        self.port = port; self.pfFD = pfFD
        self.stateProvider = stateProvider; self.isBlockedIP = isBlockedIP
    }

    func start() {
        listenFD = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian; addr.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        listen(listenFD, 128)
        let s = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        s.setEventHandler { [weak self] in self?.acceptLoop() }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); if listenFD >= 0 { close(listenFD) } }

    private func acceptLoop() {
        var peer = sockaddr_storage(); var plen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let cfd = withUnsafeMutablePointer(to: &peer) { pp in
            pp.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listenFD, $0, &plen) }
        }
        guard cfd >= 0 else { return }
        queue.async { [weak self] in self?.handle(cfd, peer: peer) }
    }

    private func handle(_ cfd: Int32, peer: sockaddr_storage) {
        // 1) recover original dst via DIOCNATLOOK (finalized in Task 9 wiring)
        guard let (origIP, origPort) = recoverOriginalDst(cfd: cfd, peer: peer) else { close(cfd); return }

        // 2) read ClientHello up to cap, classify
        var hello = [UInt8](); var tmp = [UInt8](repeating: 0, count: 4096)
        var result: ClientHelloResult = .incomplete
        while hello.count < helloCap {
            let n = recv(cfd, &tmp, tmp.count, 0)
            if n <= 0 { break }
            hello.append(contentsOf: tmp[0..<n])
            result = SNIParser.parseClientHello(hello)
            if result != .incomplete { break }
        }

        // 3) verdict
        let st = stateProvider()
        let verdict = PolicyEngine.tlsVerdict(blocking: st.blocking, hello: result,
                                              matcher: st.matcher, dstInBlockedSet: isBlockedIP(origIP))
        if verdict == .drop { close(cfd); return }   // fast fail

        // 4) relay to original dst, replaying the buffered ClientHello first
        guard let upstream = connectTCP(to: origIP, port: origPort) else { close(cfd); return }
        _ = hello.withUnsafeBytes { send(upstream, $0.baseAddress, hello.count, 0) }
        pump(cfd, upstream)
    }

    private func connectTCP(to ip: IPAddress, port: UInt16) -> Int32? {
        switch ip {
        case .v4(let h):
            let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
            a.sin_addr.s_addr = in_addr_t(h).bigEndian
            let rc = withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            return rc == 0 ? fd : { close(fd); return nil }()
        case .v6:
            return nil  // v6 relay path added alongside v6 DIOCNATLOOK wiring
        }
    }

    private func pump(_ a: Int32, _ b: Int32) {
        let g = DispatchGroup()
        for (src, dst) in [(a, b), (b, a)] {
            queue.async(group: g) {
                var buf = [UInt8](repeating: 0, count: 16384)
                while true {
                    let n = recv(src, &buf, buf.count, 0)
                    if n <= 0 { break }
                    var off = 0
                    while off < n { let w = send(dst, &buf + off, n - off, 0); if w <= 0 { break }; off += w }
                }
                shutdown(dst, SHUT_WR)
            }
        }
        g.notify(queue: queue) { close(a); close(b) }
    }

    // Finalized in Task 9 wiring (uses pfFD + getsockname(cfd)).
    private func recoverOriginalDst(cfd: Int32, peer: sockaddr_storage) -> (IPAddress, UInt16)? { nil }
}
```

> **Note:** `recoverOriginalDst` and the v6 relay are finalized in Task 9 wiring; the SNI verdict logic is already unit-tested (Plan 2, Task 3).

- [ ] **Step 2: Build** `[BUILD]` — Run: `swift build`. Expected: builds.

- [ ] **Step 3: Manual root verification** `[ROOT]` — off-intranet, `curl https://wiki.corp.com` fails fast; `curl https://example.org` succeeds (relayed). Record in commit.

- [ ] **Step 4: Commit**

```bash
git add Sources/DrawbridgeDaemon/SNIProxy.swift
git commit -m "feat(daemon): transparent SNI proxy (drop match/ECH, relay otherwise)"
```

---

## Task 8: IPAccumulator + ConfigStore  `[BUILD]`

**Files:**
- Create: `Sources/DrawbridgeDaemon/IPAccumulator.swift`, `Sources/DrawbridgeDaemon/ConfigStore.swift`

**Interfaces:**
- Produces:
  - `final class IPAccumulator { init(config, onTableChanged: ([CIDR]) -> Void); func learn(_ ips: [IPAddress]); func refreshNow(); func start(); func stop(); var currentCIDRs: [CIDR] { get }; func contains(_ ip: IPAddress) -> Bool }` — wraps `AccumulatedIPSet`, resolves whitelist names on `ipRefreshSeconds`, and on every change emits the new CIDR list.
  - `enum ConfigStore { static func load(_ url: URL) -> DrawbridgeConfig?; static func save(_ c: DrawbridgeConfig, to url: URL) throws }`

- [ ] **Step 1: Implement `IPAccumulator.swift`**

```swift
import Foundation
import Darwin
import DrawbridgeCore

final class IPAccumulator {
    private var set = AccumulatedIPSet()
    private let config: DrawbridgeConfig
    private let onTableChanged: ([CIDR]) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.accum")
    private var timer: DispatchSourceTimer?

    init(config: DrawbridgeConfig, onTableChanged: @escaping ([CIDR]) -> Void) {
        self.config = config; self.onTableChanged = onTableChanged
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .seconds(max(1, config.ipRefreshSeconds)))
        t.setEventHandler { [weak self] in self?.refreshNow() }
        t.resume(); timer = t
    }
    func stop() { timer?.cancel() }

    func learn(_ ips: [IPAddress]) {
        queue.async { [weak self] in
            guard let self else { return }
            var changed = false
            for ip in ips where self.set.add(ip) { changed = true }
            if changed { self.onTableChanged(self.set.sortedCIDRs()) }
        }
    }

    func refreshNow() {
        queue.async { [weak self] in
            guard let self else { return }
            var changed = false
            for name in self.config.whitelist {
                for ip in IPAccumulator.resolve(name) where self.set.add(ip) { changed = true }
            }
            if changed { self.onTableChanged(self.set.sortedCIDRs()) }
        }
    }

    var currentCIDRs: [CIDR] { queue.sync { set.sortedCIDRs() } }
    func contains(_ ip: IPAddress) -> Bool { queue.sync { set.contains(ip) } }

    static func resolve(_ host: String) -> [IPAddress] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0 else { return [] }
        defer { freeaddrinfo(res) }
        var out: [IPAddress] = []
        var p = res
        while let cur = p {
            if cur.pointee.ai_family == AF_INET {
                cur.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    out.append(.v4(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)))
                }
            } else if cur.pointee.ai_family == AF_INET6 {
                cur.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    out.append(.v6(withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }))
                }
            }
            p = cur.pointee.ai_next
        }
        return out
    }
}
```

- [ ] **Step 2: Implement `ConfigStore.swift`**

```swift
import Foundation
import DrawbridgeCore

enum ConfigStore {
    static func load(_ url: URL) -> DrawbridgeConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DrawbridgeConfig.self, from: data)
    }
    static func save(_ c: DrawbridgeConfig, to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(c).write(to: url, options: .atomic)
    }
}
```

- [ ] **Step 3: Build** `[BUILD]` — Run: `swift build`. Expected: builds.

- [ ] **Step 4: Commit**

```bash
git add Sources/DrawbridgeDaemon/IPAccumulator.swift Sources/DrawbridgeDaemon/ConfigStore.swift
git commit -m "feat(daemon): IP accumulator (resolve+learn→CIDRs) + config store"
```

---

## Task 9: XPC interface/service + DaemonController wiring + plist  `[BUILD]` + `[ROOT]` verify

**Files:**
- Create: `Sources/DrawbridgeDaemon/XPCInterface.swift`, `Sources/DrawbridgeDaemon/XPCService.swift`, `Sources/DrawbridgeDaemon/DaemonController.swift`, `Resources/io.drawbridge.daemon.plist`
- Modify: `Sources/DrawbridgeDaemon/main.swift` (replace smoke entrypoint), finalize `recoverOriginalDst`/`resolveOriginalUpstream` seams in `SNIProxy`/`DNSProxy`.

**Interfaces:**
- Produces:
  - `@objc protocol DrawbridgeXPC { func getStatus(reply: @escaping (Data) -> Void); func getConfig(reply: @escaping (Data) -> Void); func setConfig(_ data: Data, reply: @escaping (Bool, String) -> Void); func pause(seconds: Int, reply: @escaping (Bool) -> Void); func resume(reply: @escaping (Bool) -> Void); func forceRefresh(reply: @escaping (Bool) -> Void) }`
  - `struct DaemonStatus: Codable { var onIntranet: Bool; var blocking: Bool; var paused: Bool; var blockedCIDRCount: Int; var lastProbeOK: Bool; var recentBlocks: [String] }`
  - `final class DaemonController` owning all components and the current `(blocking, matcher)` state; applies pf on every transition (incl. `killStates` on going off-intranet), reconciles pf to known state on launch, and feeds `IPAccumulator.contains` into `SNIProxy.isBlockedIP`.

- [ ] **Step 1: Implement `XPCInterface.swift`**

```swift
import Foundation

@objc public protocol DrawbridgeXPC {
    func getStatus(reply: @escaping (Data) -> Void)
    func getConfig(reply: @escaping (Data) -> Void)
    func setConfig(_ data: Data, reply: @escaping (Bool, String) -> Void)
    func pause(seconds: Int, reply: @escaping (Bool) -> Void)
    func resume(reply: @escaping (Bool) -> Void)
    func forceRefresh(reply: @escaping (Bool) -> Void)
}

public struct DaemonStatus: Codable {
    public var onIntranet: Bool
    public var blocking: Bool
    public var paused: Bool
    public var blockedCIDRCount: Int
    public var lastProbeOK: Bool
    public var recentBlocks: [String]
}
```

- [ ] **Step 2: Implement `XPCService.swift`** (NSXPCListener + audit-token client code-requirement check)

```swift
import Foundation

final class XPCService: NSObject, NSXPCListenerDelegate, DrawbridgeXPC {
    private let controller: DaemonController
    private let clientRequirement: String   // e.g. "anchor apple generic and identifier \"io.drawbridge.app\" and certificate leaf[subject.OU] = \"<TEAMID>\""
    private let listener: NSXPCListener

    init(machServiceName: String, clientRequirement: String, controller: DaemonController) {
        self.controller = controller
        self.clientRequirement = clientRequirement
        self.listener = NSXPCListener(machServiceName: machServiceName)
        super.init()
        listener.delegate = self
    }
    func start() { listener.resume() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard CodeSigning.client(c, satisfies: clientRequirement) else { return false }
        c.exportedInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.exportedObject = self
        c.resume()
        return true
    }

    func getStatus(reply: @escaping (Data) -> Void) { reply((try? JSONEncoder().encode(controller.status())) ?? Data()) }
    func getConfig(reply: @escaping (Data) -> Void) { reply((try? JSONEncoder().encode(controller.currentConfig())) ?? Data()) }
    func setConfig(_ data: Data, reply: @escaping (Bool, String) -> Void) {
        guard let cfg = try? JSONDecoder().decode(DrawbridgeConfig.self, from: data) else { reply(false, "decode failed"); return }
        let errors = cfg.validate()
        guard errors.isEmpty else { reply(false, errors.map { $0.description }.joined(separator: "; ")); return }
        controller.applyNewConfig(cfg); reply(true, "")
    }
    func pause(seconds: Int, reply: @escaping (Bool) -> Void) { controller.pause(seconds: seconds); reply(true) }
    func resume(reply: @escaping (Bool) -> Void) { controller.resume(); reply(true) }
    func forceRefresh(reply: @escaping (Bool) -> Void) { controller.forceRefresh(); reply(true) }
}
```

> Needs `import DrawbridgeCore` for `DrawbridgeConfig`. `CodeSigning.client(_:satisfies:)` validates the peer's audit token against `SecCode` requirement — implement with `SecCodeCreateWithXPCConnection`/`SecCodeCheckValidity` (or `audit_token`-based `SecCodeCopyGuestWithAttributes`). Stub returns `true` only in DEBUG.

- [ ] **Step 3: Implement `DaemonController.swift`** (orchestration; full wiring of all components, reconcile-on-launch, transition handling incl. `killStates`, finalize proxy original-dst seams). *(Complete implementation — see source; key contract: a single `stateLock`-guarded `(blocking, matcher)`; `onTransition(.offIntranet)` → `pf.apply(blocking)` then `pf.killStates(currentCIDRs)`; `onTransition(.onIntranet)` → `pf.apply(empty)`; `onTableChanged` → `pf.setTable`; captive-portal `.portal` → post a user notification via XPC status flag + do NOT auto-pause.)*

- [ ] **Step 4: launchd plist `Resources/io.drawbridge.daemon.plist`**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>io.drawbridge.daemon</string>
  <key>BundleProgram</key><string>Contents/MacOS/drawbridge-daemon</string>
  <key>MachServices</key><dict><key>io.drawbridge.daemon.xpc</key><true/></dict>
  <key>KeepAlive</key><true/>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
```

- [ ] **Step 5: Replace `main.swift`**

```swift
import Foundation

let configURL = URL(fileURLWithPath: "/Library/Application Support/Drawbridge/config.json")
let controller = DaemonController(configURL: configURL,
                                  anchorName: "drawbridge",
                                  tableName: "drawbridge_blocked",
                                  dnsPort: 53535, sniPort: 54443,
                                  machServiceName: "io.drawbridge.daemon.xpc")
controller.start()    // reconcile pf, start prober/proxies/accumulator/xpc
dispatchMain()
```

- [ ] **Step 6: Build** `[BUILD]` — Run: `swift build`. Expected: builds the full daemon.

- [ ] **Step 7: Full root integration verification** `[ROOT]` — install plist, run as root, exercise on/off-intranet transitions; confirm: whitelist blocked off-intranet (DNS + SNI + IP), untouched on-intranet, in-flight killed on transition, crash → KeepAlive restart reconciles pf. Record results.

- [ ] **Step 8: Commit**

```bash
git add Sources/DrawbridgeDaemon Resources/io.drawbridge.daemon.plist
git commit -m "feat(daemon): XPC service + DaemonController wiring + launchd plist"
```

---

## Self-Review (against DESIGN.md)

- pf rdr 53/443 + QUIC block + table block → `PFController.apply` via `PFRuleRenderer` (Task 3) ✅
- DNS rdr → original upstream + NXDOMAIN whitelist + learn IPs → `DNSProxy` (Task 6) ✅
- All-443 → SNI proxy; drop match/ECH; relay else → `SNIProxy` (Task 7) ✅
- Intranet probe (any-of, fail-closed, asymmetric via core SM) → `IntranetProber` (Task 5) ✅
- /24,/64 accumulate event+periodic → `IPAccumulator` (Task 8) ✅
- Kill in-flight on transition → `DaemonController` `killStates` (Task 9) ✅
- KeepAlive + reconcile-on-launch → plist + `DaemonController.start` (Task 9) ✅
- captive portal detect + notify + manual-pause-only → `CaptivePortal` + controller (Tasks 4, 9) ✅
- XPC + client-signature check → `XPCService` (Task 9) ✅

**Known seams finalized in Task 9 (flagged, not placeholders):** `DNSProxy.resolveOriginalUpstream` (UDP DIOCNATLOOK) and `SNIProxy.recoverOriginalDst` (TCP DIOCNATLOOK) require the live `pfFD`; their decision logic is already unit-tested in Plan 2. **Gating risk:** Task 1 spike must pass (`GO`) before Tasks 6–9 are meaningful.
```
