# DrawbridgeCore (Policy Engine) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `DrawbridgeCore`, a pure (no-I/O) Swift library containing all of Drawbridge's decision logic — domain matching, intranet state machine, IP/CIDR accumulation, config validation, and pf-anchor rule rendering — fully covered by unit tests.

**Architecture:** A Swift Package Manager library target with zero side effects: every type takes inputs and returns outputs, so it is exhaustively unit-testable without sockets, pf, or root. The daemon (Plan 3) and app (Plan 4) import this library and wrap it in thin I/O shells. This plan is self-contained: it compiles and its test suite passes on its own.

**Tech Stack:** Swift 5.9, Swift Package Manager, XCTest, Darwin C interop (`inet_pton`/`inet_ntop`) for IP parsing/formatting.

## Global Constraints

- Platform floor: macOS 13 (Ventura) — `platforms: [.macOS(.v13)]`.
- Library has **no I/O and no dependencies** beyond the Darwin/Foundation system libraries. No networking, no file access, no `Process`, no pf calls in this target.
- All public types are `public`; helpers are `internal`. Value types (`struct`/`enum`) preferred; logic is deterministic and side-effect-free.
- IP-bearing config fields (probe endpoints) are **IP literals**, never hostnames (probes must not depend on DNS).
- Whitelist matching is **case-insensitive, dot-boundary suffix** matching.
- An **empty whitelist is valid** (degrades to "do nothing") — never a validation error.
- Default intranet state is **`offIntranet`** (fail-closed).

---

## File Structure

```
Drawbridge/
├── Package.swift                                  # SPM manifest: DrawbridgeCore lib + test target
├── Sources/DrawbridgeCore/
│   ├── DomainMatcher.swift                         # suffix matching (dot-boundary, case-insensitive)
│   ├── IPAddress.swift                             # v4/v6 parse + present; /24,/64 CIDR; AccumulatedIPSet
│   ├── IntranetStateMachine.swift                  # probe rounds → on/off with asymmetric hysteresis
│   ├── Config.swift                                # DrawbridgeConfig + ProbeEndpoint + validation
│   └── PFRuleRenderer.swift                         # render pf anchor ruleset text from state
└── Tests/DrawbridgeCoreTests/
    ├── DomainMatcherTests.swift
    ├── IPAddressTests.swift
    ├── IntranetStateMachineTests.swift
    ├── ConfigTests.swift
    └── PFRuleRendererTests.swift
```

Each source file owns one responsibility and is small enough to hold in context. Tasks below map 1:1 to these files; Task 1 also creates the package skeleton and git repo.

---

## Task 1: Package skeleton + DomainMatcher

**Files:**
- Create: `Package.swift`
- Create: `Sources/DrawbridgeCore/DomainMatcher.swift`
- Test: `Tests/DrawbridgeCoreTests/DomainMatcherTests.swift`

**Interfaces:**
- Consumes: nothing (first task).
- Produces:
  - `struct DomainMatcher { init(whitelist: [String]); func matches(_ host: String) -> Bool }`
  - `internal static func DomainMatcher.normalize(_ s: String) -> String` (lowercase, strip leading/trailing dots) — reused by `Config`.

- [ ] **Step 1: Initialize the package and git repo**

Run from `/Users/xhinliang/ohmycodes/Drawbridge`:

```bash
git init
cat > Package.swift <<'EOF'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DrawbridgeCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DrawbridgeCore", targets: ["DrawbridgeCore"]),
    ],
    targets: [
        .target(name: "DrawbridgeCore"),
        .testTarget(name: "DrawbridgeCoreTests", dependencies: ["DrawbridgeCore"]),
    ]
)
EOF
mkdir -p Sources/DrawbridgeCore Tests/DrawbridgeCoreTests
cat > .gitignore <<'EOF'
.build/
.DS_Store
*.xcodeproj
.swiftpm/
EOF
```

- [ ] **Step 2: Write the failing test**

Create `Tests/DrawbridgeCoreTests/DomainMatcherTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class DomainMatcherTests: XCTestCase {
    func test_emptyWhitelistMatchesNothing() {
        let m = DomainMatcher(whitelist: [])
        XCTAssertFalse(m.matches("corp.com"))
    }

    func test_exactMatch() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        XCTAssertTrue(m.matches("corp.com"))
    }

    func test_subdomainMatches() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        XCTAssertTrue(m.matches("wiki.corp.com"))
        XCTAssertTrue(m.matches("a.b.corp.com"))
    }

    func test_siblingSuffixDoesNotMatch() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        XCTAssertFalse(m.matches("evilcorp.com"))
        XCTAssertFalse(m.matches("notcorp.com"))
    }

    func test_caseInsensitiveAndTrailingDot() {
        let m = DomainMatcher(whitelist: ["Corp.COM"])
        XCTAssertTrue(m.matches("WIKI.corp.com."))
    }

    func test_unrelatedDomainDoesNotMatch() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        XCTAssertFalse(m.matches("example.org"))
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `swift test --filter DomainMatcherTests`
Expected: FAIL — compile error, `DomainMatcher` is undefined.

- [ ] **Step 4: Write minimal implementation**

Create `Sources/DrawbridgeCore/DomainMatcher.swift`:

```swift
/// Case-insensitive, dot-boundary suffix matcher for the domain whitelist.
public struct DomainMatcher {
    private let suffixes: [String]

    public init(whitelist: [String]) {
        self.suffixes = whitelist
            .map { DomainMatcher.normalize($0) }
            .filter { !$0.isEmpty }
    }

    /// True if `host` equals a whitelist entry or is a subdomain of one.
    public func matches(_ host: String) -> Bool {
        let h = DomainMatcher.normalize(host)
        guard !h.isEmpty else { return false }
        for s in suffixes where h == s || h.hasSuffix("." + s) {
            return true
        }
        return false
    }

    /// Lowercase and strip leading/trailing dots. Shared with Config validation.
    static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        while t.hasSuffix(".") { t.removeLast() }
        while t.hasPrefix(".") { t.removeFirst() }
        return t
    }
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `swift test --filter DomainMatcherTests`
Expected: PASS (6 tests).

- [ ] **Step 6: Commit**

```bash
git add Package.swift .gitignore Sources/DrawbridgeCore/DomainMatcher.swift Tests/DrawbridgeCoreTests/DomainMatcherTests.swift
git commit -m "feat(core): package skeleton + dot-boundary domain matcher"
```

---

## Task 2: IPAddress, CIDR, AccumulatedIPSet

**Files:**
- Create: `Sources/DrawbridgeCore/IPAddress.swift`
- Test: `Tests/DrawbridgeCoreTests/IPAddressTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum IPAddress: Hashable { case v4(UInt32); case v6([UInt8]) }`
  - `IPAddress.init?(_ string: String)` (parse v4 or v6, else nil)
  - `var IPAddress.presentation: String` (canonical text form)
  - `func IPAddress.cidr() -> CIDR` (/24 for v4, /64 for v6)
  - `struct CIDR: Hashable, CustomStringConvertible { let address: IPAddress; let prefixLength: Int }` with `description` like `"1.2.3.0/24"`
  - `struct AccumulatedIPSet: Equatable { mutating func add(_ ip: IPAddress) -> Bool; func contains(_ ip: IPAddress) -> Bool; func sortedCIDRs() -> [CIDR] }`

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/IPAddressTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class IPAddressTests: XCTestCase {
    func test_parseV4() {
        XCTAssertEqual(IPAddress("1.2.3.4"), IPAddress("1.2.3.4"))
        XCTAssertNotNil(IPAddress("255.255.255.255"))
    }

    func test_parseV6() {
        XCTAssertNotNil(IPAddress("2001:db8::1"))
        XCTAssertNotNil(IPAddress("::1"))
    }

    func test_rejectsGarbage() {
        XCTAssertNil(IPAddress("not-an-ip"))
        XCTAssertNil(IPAddress("999.1.1.1"))
        XCTAssertNil(IPAddress(""))
    }

    func test_v4Presentation() {
        XCTAssertEqual(IPAddress("1.2.3.4")?.presentation, "1.2.3.4")
    }

    func test_v4ExpandsTo24() {
        let c = IPAddress("1.2.3.4")!.cidr()
        XCTAssertEqual(c.prefixLength, 24)
        XCTAssertEqual(c.description, "1.2.3.0/24")
    }

    func test_v6ExpandsTo64() {
        let c = IPAddress("2001:db8:0:0:dead:beef:1:2")!.cidr()
        XCTAssertEqual(c.prefixLength, 64)
        XCTAssertEqual(c.description, "2001:db8::/64")
    }

    func test_accumulateDedupesByPrefix() {
        var set = AccumulatedIPSet()
        XCTAssertTrue(set.add(IPAddress("1.2.3.4")!))   // newly added
        XCTAssertFalse(set.add(IPAddress("1.2.3.99")!)) // same /24 → not new
        XCTAssertTrue(set.add(IPAddress("9.9.9.9")!))
        XCTAssertEqual(set.sortedCIDRs().count, 2)
    }

    func test_membershipByPrefix() {
        var set = AccumulatedIPSet()
        _ = set.add(IPAddress("1.2.3.4")!)
        XCTAssertTrue(set.contains(IPAddress("1.2.3.250")!)) // same /24
        XCTAssertFalse(set.contains(IPAddress("1.2.4.1")!))
    }

    func test_sortedCIDRsDeterministicOrder() {
        var set = AccumulatedIPSet()
        _ = set.add(IPAddress("9.9.9.9")!)
        _ = set.add(IPAddress("1.2.3.4")!)
        XCTAssertEqual(set.sortedCIDRs().map { $0.description },
                       ["1.2.3.0/24", "9.9.9.0/24"])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter IPAddressTests`
Expected: FAIL — `IPAddress` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/IPAddress.swift`:

```swift
import Darwin

/// A parsed IPv4 or IPv6 address.
public enum IPAddress: Hashable {
    case v4(UInt32)     // host byte order
    case v6([UInt8])    // 16 bytes, network order

    /// Parse a textual IPv4 or IPv6 address. Returns nil if neither parses.
    public init?(_ string: String) {
        var a4 = in_addr()
        if string.withCString({ inet_pton(AF_INET, $0, &a4) }) == 1 {
            self = .v4(UInt32(bigEndian: a4.s_addr))
            return
        }
        var a6 = in6_addr()
        if string.withCString({ inet_pton(AF_INET6, $0, &a6) }) == 1 {
            let bytes = withUnsafeBytes(of: &a6) { Array($0) }
            self = .v6(bytes)
            return
        }
        return nil
    }

    /// Canonical text form (uses the platform `inet_ntop`).
    public var presentation: String {
        switch self {
        case .v4(let host):
            var addr = in_addr(s_addr: in_addr_t(host).bigEndian)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
            return String(cString: buf)
        case .v6(let bytes):
            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { $0.copyBytes(from: bytes) }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN))
            return String(cString: buf)
        }
    }

    /// The covering prefix used for blocking: /24 for v4, /64 for v6.
    public func cidr() -> CIDR {
        switch self {
        case .v4(let host):
            return CIDR(address: .v4(host & 0xFFFF_FF00), prefixLength: 24)
        case .v6(var bytes):
            for i in 8..<16 { bytes[i] = 0 }
            return CIDR(address: .v6(bytes), prefixLength: 64)
        }
    }
}

/// A network prefix (the unit Drawbridge blocks at).
public struct CIDR: Hashable, CustomStringConvertible {
    public let address: IPAddress
    public let prefixLength: Int

    public init(address: IPAddress, prefixLength: Int) {
        self.address = address
        self.prefixLength = prefixLength
    }

    public var description: String { "\(address.presentation)/\(prefixLength)" }
}

/// The growing set of whitelist-derived prefixes the daemon will block.
public struct AccumulatedIPSet: Equatable {
    private var cidrs: Set<CIDR> = []

    public init() {}

    /// Insert an IP's covering prefix. Returns true if it was newly added.
    @discardableResult
    public mutating func add(_ ip: IPAddress) -> Bool {
        cidrs.insert(ip.cidr()).inserted
    }

    /// True if `ip`'s covering prefix is in the set.
    public func contains(_ ip: IPAddress) -> Bool {
        cidrs.contains(ip.cidr())
    }

    /// Deterministically ordered prefixes (for stable pf-table rendering).
    public func sortedCIDRs() -> [CIDR] {
        cidrs.sorted { $0.description < $1.description }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter IPAddressTests`
Expected: PASS (9 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeCore/IPAddress.swift Tests/DrawbridgeCoreTests/IPAddressTests.swift
git commit -m "feat(core): IP parse/present + /24,/64 CIDR accumulation set"
```

---

## Task 3: IntranetStateMachine (asymmetric hysteresis)

**Files:**
- Create: `Sources/DrawbridgeCore/IntranetStateMachine.swift`
- Test: `Tests/DrawbridgeCoreTests/IntranetStateMachineTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum IntranetState: Equatable { case onIntranet, offIntranet }`
  - `struct IntranetStateMachine { init(successThreshold: Int = 2); var state: IntranetState { get }; mutating func record(anySucceeded: Bool) -> IntranetState? }`
  - Contract: starts `offIntranet`; a failed round forces `offIntranet` **immediately** and resets the counter; `successThreshold` consecutive successes flip `offIntranet → onIntranet`; `record` returns the new state only on a transition (else nil).

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/IntranetStateMachineTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class IntranetStateMachineTests: XCTestCase {
    func test_defaultsToOffIntranet() {
        let sm = IntranetStateMachine(successThreshold: 2)
        XCTAssertEqual(sm.state, .offIntranet)
    }

    func test_needsThresholdConsecutiveSuccessesToTurnOn() {
        var sm = IntranetStateMachine(successThreshold: 2)
        XCTAssertNil(sm.record(anySucceeded: true))   // 1st success: still off
        XCTAssertEqual(sm.state, .offIntranet)
        XCTAssertEqual(sm.record(anySucceeded: true), .onIntranet) // 2nd: flip
        XCTAssertEqual(sm.state, .onIntranet)
    }

    func test_noTransitionEmittedWhenStayingOn() {
        var sm = IntranetStateMachine(successThreshold: 1)
        XCTAssertEqual(sm.record(anySucceeded: true), .onIntranet)
        XCTAssertNil(sm.record(anySucceeded: true))   // already on → no transition
    }

    func test_failureFlipsToOffImmediately() {
        var sm = IntranetStateMachine(successThreshold: 1)
        _ = sm.record(anySucceeded: true)             // on
        XCTAssertEqual(sm.record(anySucceeded: false), .offIntranet)
        XCTAssertEqual(sm.state, .offIntranet)
    }

    func test_failureResetsSuccessCounter() {
        var sm = IntranetStateMachine(successThreshold: 2)
        _ = sm.record(anySucceeded: true)             // 1 success
        _ = sm.record(anySucceeded: false)            // reset, still off
        XCTAssertNil(sm.record(anySucceeded: true))   // only 1 success again → off
        XCTAssertEqual(sm.state, .offIntranet)
    }

    func test_failureWhileOffEmitsNoTransition() {
        var sm = IntranetStateMachine(successThreshold: 2)
        XCTAssertNil(sm.record(anySucceeded: false))  // off → off, no transition
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter IntranetStateMachineTests`
Expected: FAIL — `IntranetStateMachine` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/IntranetStateMachine.swift`:

```swift
public enum IntranetState: Equatable {
    case onIntranet
    case offIntranet
}

/// Turns a stream of probe-round results into an intranet/off-intranet state
/// with asymmetric hysteresis: drop to off instantly (fail-closed), rise to on
/// only after `successThreshold` consecutive successful rounds.
public struct IntranetStateMachine {
    public let successThreshold: Int
    public private(set) var state: IntranetState
    private var consecutiveSuccesses: Int

    public init(successThreshold: Int = 2) {
        precondition(successThreshold >= 1, "successThreshold must be >= 1")
        self.successThreshold = successThreshold
        self.state = .offIntranet
        self.consecutiveSuccesses = 0
    }

    /// Feed one probe round (`anySucceeded` = at least one endpoint reachable).
    /// Returns the new state iff it changed, else nil.
    @discardableResult
    public mutating func record(anySucceeded: Bool) -> IntranetState? {
        let previous = state
        if anySucceeded {
            consecutiveSuccesses += 1
            if state == .offIntranet, consecutiveSuccesses >= successThreshold {
                state = .onIntranet
            }
        } else {
            consecutiveSuccesses = 0
            state = .offIntranet
        }
        return state == previous ? nil : state
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter IntranetStateMachineTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeCore/IntranetStateMachine.swift Tests/DrawbridgeCoreTests/IntranetStateMachineTests.swift
git commit -m "feat(core): intranet state machine with asymmetric hysteresis"
```

---

## Task 4: Config + validation

**Files:**
- Create: `Sources/DrawbridgeCore/Config.swift`
- Test: `Tests/DrawbridgeCoreTests/ConfigTests.swift`

**Interfaces:**
- Consumes: `IPAddress` (Task 2), `DomainMatcher.normalize` (Task 1).
- Produces:
  - `struct ProbeEndpoint: Codable, Equatable { var host: String; var port: UInt16 }`
  - `struct DrawbridgeConfig: Codable, Equatable { var whitelist: [String]; var probeEndpoints: [ProbeEndpoint]; var probeIntervalSeconds: Int; var probeTimeoutMillis: Int; var successThreshold: Int; var ipRefreshSeconds: Int }` with a default-args initializer.
  - `enum ConfigValidationError: Equatable, CustomStringConvertible { case invalidDomain(String); case invalidProbeHost(String); case invalidProbePort(String); case noProbeEndpoints; case invalidSetting(String) }`
  - `func DrawbridgeConfig.validate() -> [ConfigValidationError]`
  - `static func DrawbridgeConfig.isValidDomain(_ s: String) -> Bool`
  - Contract: empty `whitelist` is valid; `probeEndpoints` must be non-empty and every host must parse as an `IPAddress` with `port != 0`; numeric settings must be `>= 1`.

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/ConfigTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class ConfigTests: XCTestCase {
    private func validConfig() -> DrawbridgeConfig {
        DrawbridgeConfig(
            whitelist: ["corp.com", "internal.example.io"],
            probeEndpoints: [ProbeEndpoint(host: "10.0.0.1", port: 443)]
        )
    }

    func test_validConfigHasNoErrors() {
        XCTAssertTrue(validConfig().validate().isEmpty)
    }

    func test_emptyWhitelistIsAllowed() {
        var c = validConfig()
        c.whitelist = []
        XCTAssertTrue(c.validate().isEmpty)
    }

    func test_invalidDomainReported() {
        var c = validConfig()
        c.whitelist = ["corp.com", "not_a domain!"]
        XCTAssertTrue(c.validate().contains(.invalidDomain("not_a domain!")))
    }

    func test_probeHostMustBeIPLiteral() {
        var c = validConfig()
        c.probeEndpoints = [ProbeEndpoint(host: "gateway.corp.com", port: 443)]
        XCTAssertTrue(c.validate().contains(.invalidProbeHost("gateway.corp.com")))
    }

    func test_probePortZeroReported() {
        var c = validConfig()
        c.probeEndpoints = [ProbeEndpoint(host: "10.0.0.1", port: 0)]
        XCTAssertTrue(c.validate().contains(.invalidProbePort("10.0.0.1:0")))
    }

    func test_noProbeEndpointsReported() {
        var c = validConfig()
        c.probeEndpoints = []
        XCTAssertTrue(c.validate().contains(.noProbeEndpoints))
    }

    func test_nonPositiveSettingReported() {
        var c = validConfig()
        c.probeIntervalSeconds = 0
        XCTAssertTrue(c.validate().contains(.invalidSetting("probeIntervalSeconds")))
    }

    func test_jsonRoundTrip() throws {
        let c = validConfig()
        let data = try JSONEncoder().encode(c)
        let decoded = try JSONDecoder().decode(DrawbridgeConfig.self, from: data)
        XCTAssertEqual(decoded, c)
    }

    func test_domainValidatorBoundaries() {
        XCTAssertTrue(DrawbridgeConfig.isValidDomain("a.b-c.example.com"))
        XCTAssertFalse(DrawbridgeConfig.isValidDomain("singlelabel"))    // need >= 2 labels
        XCTAssertFalse(DrawbridgeConfig.isValidDomain("-bad.example.com"))
        XCTAssertFalse(DrawbridgeConfig.isValidDomain("bad-.example.com"))
        XCTAssertFalse(DrawbridgeConfig.isValidDomain("white space.com"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ConfigTests`
Expected: FAIL — `DrawbridgeConfig` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/Config.swift`:

```swift
import Foundation

/// One intranet-probe target. `host` is an IP literal (never a hostname).
public struct ProbeEndpoint: Codable, Equatable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// The full, user-editable Drawbridge configuration.
public struct DrawbridgeConfig: Codable, Equatable {
    public var whitelist: [String]
    public var probeEndpoints: [ProbeEndpoint]
    public var probeIntervalSeconds: Int
    public var probeTimeoutMillis: Int
    public var successThreshold: Int
    public var ipRefreshSeconds: Int

    public init(
        whitelist: [String] = [],
        probeEndpoints: [ProbeEndpoint] = [],
        probeIntervalSeconds: Int = 7,
        probeTimeoutMillis: Int = 1000,
        successThreshold: Int = 2,
        ipRefreshSeconds: Int = 600
    ) {
        self.whitelist = whitelist
        self.probeEndpoints = probeEndpoints
        self.probeIntervalSeconds = probeIntervalSeconds
        self.probeTimeoutMillis = probeTimeoutMillis
        self.successThreshold = successThreshold
        self.ipRefreshSeconds = ipRefreshSeconds
    }
}

public enum ConfigValidationError: Equatable, CustomStringConvertible {
    case invalidDomain(String)
    case invalidProbeHost(String)
    case invalidProbePort(String)
    case noProbeEndpoints
    case invalidSetting(String)

    public var description: String {
        switch self {
        case .invalidDomain(let d):   return "invalid whitelist domain: \(d)"
        case .invalidProbeHost(let h): return "probe host is not an IP literal: \(h)"
        case .invalidProbePort(let e): return "probe port must be 1-65535: \(e)"
        case .noProbeEndpoints:        return "at least one probe endpoint is required"
        case .invalidSetting(let s):   return "setting must be >= 1: \(s)"
        }
    }
}

public extension DrawbridgeConfig {
    /// Returns all validation problems (empty array = valid).
    func validate() -> [ConfigValidationError] {
        var errors: [ConfigValidationError] = []

        for domain in whitelist where !DrawbridgeConfig.isValidDomain(domain) {
            errors.append(.invalidDomain(domain))
        }

        if probeEndpoints.isEmpty {
            errors.append(.noProbeEndpoints)
        }
        for ep in probeEndpoints {
            if IPAddress(ep.host) == nil {
                errors.append(.invalidProbeHost(ep.host))
            }
            if ep.port == 0 {
                errors.append(.invalidProbePort("\(ep.host):\(ep.port)"))
            }
        }

        if probeIntervalSeconds < 1 { errors.append(.invalidSetting("probeIntervalSeconds")) }
        if probeTimeoutMillis < 1   { errors.append(.invalidSetting("probeTimeoutMillis")) }
        if successThreshold < 1     { errors.append(.invalidSetting("successThreshold")) }
        if ipRefreshSeconds < 1     { errors.append(.invalidSetting("ipRefreshSeconds")) }

        return errors
    }

    /// A pragmatic hostname check: >= 2 dot-separated labels, each 1-63 chars
    /// of ASCII letters/digits/hyphen, hyphen not leading/trailing.
    static func isValidDomain(_ s: String) -> Bool {
        let host = DomainMatcher.normalize(s)
        guard !host.isEmpty, host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.count) else { return false }
            guard label.first != "-", label.last != "-" else { return false }
            for ch in label {
                guard ch.isASCII, ch.isLetter || ch.isNumber || ch == "-" else { return false }
            }
        }
        return true
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ConfigTests`
Expected: PASS (9 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeCore/Config.swift Tests/DrawbridgeCoreTests/ConfigTests.swift
git commit -m "feat(core): config model + validation (IP-literal probes, domain syntax)"
```

---

## Task 5: PFRuleRenderer

**Files:**
- Create: `Sources/DrawbridgeCore/PFRuleRenderer.swift`
- Test: `Tests/DrawbridgeCoreTests/PFRendererTests.swift`

**Interfaces:**
- Consumes: nothing (operates on a plain input struct).
- Produces:
  - `struct PFRenderInput: Equatable { var blocking: Bool; var daemonUID: UInt32; var dnsProxyPort: UInt16; var sniProxyPort: UInt16; var blockedTableName: String }`
  - `enum PFRuleRenderer { static func renderAnchor(_ input: PFRenderInput) -> String }`
  - Contract: `blocking == false` → empty string (anchor does nothing). `blocking == true` → a pf ruleset that (a) declares the blocked table, (b) `rdr`s TCP+UDP port 53 and TCP port 443 (v4 and v6) to the local proxies, (c) `block drop`s outbound UDP 443 (QUIC), (d) `block return`s traffic to the blocked table — every rule excluding the daemon's own uid via `user != <uid>` to prevent relay loops.
  - **NOTE for Plan 3:** This renderer is the *single source of truth* for pf syntax. The daemon spike (Plan 3, Task 1) validates that macOS pf accepts and honors these rules for locally-originated traffic; any syntax fix lands here in one place.

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/PFRendererTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class PFRendererTests: XCTestCase {
    private func input(blocking: Bool) -> PFRenderInput {
        PFRenderInput(
            blocking: blocking,
            daemonUID: 555,
            dnsProxyPort: 5353,
            sniProxyPort: 8443,
            blockedTableName: "drawbridge_blocked"
        )
    }

    func test_notBlockingRendersEmptyAnchor() {
        XCTAssertEqual(PFRuleRenderer.renderAnchor(input(blocking: false)), "")
    }

    func test_blockingDeclaresTable() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        XCTAssertTrue(out.contains("table <drawbridge_blocked> persist"))
    }

    func test_redirectsDNSAndTLSForBothFamilies() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        XCTAssertTrue(out.contains("port 53 user != 555 -> 127.0.0.1 port 5353"))
        XCTAssertTrue(out.contains("port 53 user != 555 -> ::1 port 5353"))
        XCTAssertTrue(out.contains("port 443 user != 555 -> 127.0.0.1 port 8443"))
        XCTAssertTrue(out.contains("port 443 user != 555 -> ::1 port 8443"))
    }

    func test_killsQUIC() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        XCTAssertTrue(out.contains("block drop out quick proto udp from any to any port 443 user != 555"))
    }

    func test_blocksAccumulatedTable() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        XCTAssertTrue(out.contains("block return out quick from any to <drawbridge_blocked> user != 555"))
    }

    func test_everyRuleExcludesDaemonUID() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        for line in out.split(separator: "\n") where line.contains("rdr") || line.contains("block") {
            XCTAssertTrue(line.contains("user != 555"), "rule must exclude daemon uid: \(line)")
        }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PFRendererTests`
Expected: FAIL — `PFRuleRenderer` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/PFRuleRenderer.swift`:

```swift
/// Inputs needed to render the Drawbridge pf anchor for the current state.
public struct PFRenderInput: Equatable {
    public var blocking: Bool          // true when off-intranet
    public var daemonUID: UInt32       // excluded from every rule to avoid relay loops
    public var dnsProxyPort: UInt16
    public var sniProxyPort: UInt16
    public var blockedTableName: String

    public init(blocking: Bool, daemonUID: UInt32, dnsProxyPort: UInt16,
                sniProxyPort: UInt16, blockedTableName: String) {
        self.blocking = blocking
        self.daemonUID = daemonUID
        self.dnsProxyPort = dnsProxyPort
        self.sniProxyPort = sniProxyPort
        self.blockedTableName = blockedTableName
    }
}

/// Renders the pf anchor ruleset text. Single source of truth for pf syntax.
public enum PFRuleRenderer {
    public static func renderAnchor(_ i: PFRenderInput) -> String {
        guard i.blocking else { return "" }
        let uid = i.daemonUID
        let table = i.blockedTableName
        let lines: [String] = [
            "table <\(table)> persist",
            // DNS interception (transparent): TCP+UDP 53 → local DNS proxy
            "rdr pass inet proto { tcp udp } from any to any port 53 user != \(uid) -> 127.0.0.1 port \(i.dnsProxyPort)",
            "rdr pass inet6 proto { tcp udp } from any to any port 53 user != \(uid) -> ::1 port \(i.dnsProxyPort)",
            // TLS interception: TCP 443 → local SNI proxy
            "rdr pass inet proto tcp from any to any port 443 user != \(uid) -> 127.0.0.1 port \(i.sniProxyPort)",
            "rdr pass inet6 proto tcp from any to any port 443 user != \(uid) -> ::1 port \(i.sniProxyPort)",
            // Kill QUIC so HTTP/3 falls back to TCP 443 (which we inspect)
            "block drop out quick proto udp from any to any port 443 user != \(uid)",
            "block drop out quick inet6 proto udp from any to any port 443 user != \(uid)",
            // Block non-443 traffic to accumulated whitelist prefixes (fast RST)
            "block return out quick from any to <\(table)> user != \(uid)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PFRendererTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: PASS — all tests across all five files (36 tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/DrawbridgeCore/PFRuleRenderer.swift Tests/DrawbridgeCoreTests/PFRendererTests.swift
git commit -m "feat(core): pf anchor renderer (rdr 53/443, QUIC kill, table block)"
```

---

## Self-Review (against DESIGN.md)

**Spec coverage** — Core-logic items in DESIGN.md:
- 后缀匹配(dot-boundary, case-insensitive) → Task 1 ✅
- /24 (v6 /64) 累积 + 成员判断 + 去重 → Task 2 ✅
- 主动探测 + fail-closed 默认 + 非对称迟滞 → Task 3 ✅
- 配置(白名单后缀、探测端点 IP:port 一组)+ 校验 + 热重载用的 JSON 编解码 → Task 4 ✅
- pf 规则:rdr 53/443、QUIC kill、累积表 block、`user != uid` 防环、空(不封)状态 → Task 5 ✅

Items intentionally **deferred to later plans** (not Core, not gaps): DNS message parse/NXDOMAIN/ECH-strip and TLS ClientHello SNI parse → **Plan 2**; pf application/`DIOCNATLOOK`/proxies/prober/accumulator/XPC/SMAppService → **Plan 3**; menu-bar UI, pause, logs → **Plan 4**.

**Placeholder scan:** none — every step has complete, compilable code and an exact command + expected result.

**Type consistency:** `DomainMatcher.normalize` (Task 1) is reused in `Config.isValidDomain` (Task 4) with the same signature. `IPAddress`/`CIDR`/`AccumulatedIPSet` (Task 2) are consumed by `Config.validate` (`IPAddress(_:)`). `PFRenderInput.blockedTableName` matches the table name asserted in tests. No name drift.

---

## Subsequent Plans (outline — flesh out when reached)

These are separate plans because each is an independent subsystem with its own test cycle. Listed here so the decomposition is visible; expand each with `superpowers:writing-plans` when its predecessor is green.

### Plan 2 — Wire-format parsers (`DrawbridgeCore`, pure, TDD)
- `SNIParser.parseClientHello(_:) -> ClientHelloResult { .sni(String) | .noSNI | .encrypted(ECH) | .notTLS | .incomplete }` — parse TLS record + handshake + `server_name`(0) / `encrypted_client_hello`(0xfe0d) extensions. Tests use crafted ClientHello byte fixtures.
- `DNSMessage`: parse question name/qtype; synthesize `NXDOMAIN` from a query (copy header+question, set QR=1/RCODE=3, zero counts); extract A/AAAA answers (for accumulation); detect/strip HTTPS/SVCB (type 65) ECH key. Tests use captured DNS packet fixtures.
- Decision encoder: given `(matcher, state, sniResult/dnsName)` produce the verdict (drop / relay / NXDOMAIN / passthrough) — the policy that the proxies execute. Pure and unit-tested.

### Plan 3 — Root daemon (`DrawbridgeDaemon`, integration)
- **Task 1 is a GO/NO-GO SPIKE** (the #1 risk): prove macOS `pf` can transparently `rdr` *locally-originated* TCP 443 to a local listener and that the listener can recover the original destination via `/dev/pf` `DIOCNATLOOK`. Acceptance: a throwaway local listener receives a redirected connection and prints the correct original dst. **If it cannot**, stop and revisit architecture (fallback: `NETransparentProxyProvider`, accepting the entitlement/signing cost we previously rejected).
- `PFController` (apply/flush anchor via `pfctl -a drawbridge -f -`, populate table via `pfctl -t … -T replace`, kill states via `pfctl -k`, read original dst via `DIOCNATLOOK`).
- `DNSProxy` (UDP/TCP :N) and `SNIProxy` (TCP :M) wrapping Plan-2 parsers + relay.
- `IntranetProber` (TCP-connect probe rounds → `IntranetStateMachine`, drives PFController).
- `IPAccumulator` (resolve whitelist on interval/network-change + learn from `DNSProxy`).
- `XPCService` (NSXPCListener Mach service + audit-token client-signature check) exposing: `getStatus`, `getConfig`, `setConfig`, `pause(duration)`/`resume`, `getRecentBlocks`, `forceRefreshIPTable`.
- `DaemonController` (orchestration + reconcile-pf-to-known-state on every launch; captive-portal detection → emit notify event).
- launchd plist + `SMAppService.daemon` registration assets.

### Plan 4 — Menu-bar app (`DrawbridgeApp`, SwiftUI/AppKit)
- XPC client; status display (on/off intranet, blocking, paused); config editor with validation feedback; block-log viewer; one-click pause; captive-portal notification + pause action; `SMAppService` register/approve flow.
```
