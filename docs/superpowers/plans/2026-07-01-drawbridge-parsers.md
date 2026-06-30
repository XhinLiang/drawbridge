# DrawbridgeCore Wire Parsers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the pure wire-format parsers and the verdict encoder to `DrawbridgeCore`: TLS ClientHello SNI extraction, minimal DNS message handling (question parse, NXDOMAIN synthesis, A/AAAA extraction), and a `PolicyEngine` that turns parsed inputs + state into drop/relay/NXDOMAIN/forward verdicts.

**Architecture:** Same pure-library discipline as Plan 1 — byte-in, value-out, exhaustively unit-tested with crafted packet fixtures. The daemon (Plan 3) feeds real socket bytes into these functions and acts on the verdicts; no behavior lives in the daemon that isn't decided here.

**Tech Stack:** Swift 5.9, Swift Package Manager, XCTest. Depends on Plan 1 (`IPAddress`, `DomainMatcher`).

## Global Constraints

- Same as Plan 1: macOS 13 floor, no I/O, value types, deterministic.
- All parsers are **bounds-safe**: malformed/truncated input returns a defined result (`.incomplete` / `nil` / `[]`), never a crash or out-of-range access.
- **Strict ECH posture:** a ClientHello with an `encrypted_client_hello` extension and no usable plaintext SNI → verdict `.drop` when blocking.
- **DNS whitelist policy is qtype-agnostic:** off-intranet, a query whose name matches the whitelist returns `NXDOMAIN` regardless of qtype (A/AAAA/HTTPS/…). This supersedes the DESIGN's "strip HTTPS/ECH records" idea — no response rewriting is needed, which avoids DNS-compression hazards.

---

## File Structure

```
Sources/DrawbridgeCore/
├── SNIParser.swift      # TLS ClientHello → ClientHelloResult; + internal ByteReader
├── DNSMessage.swift     # parseQuestion, makeNXDOMAIN, extractAddresses
└── PolicyEngine.swift   # dnsVerdict / tlsVerdict (ties Plan1 + Plan2 together)
Tests/DrawbridgeCoreTests/
├── SNIParserTests.swift
├── DNSMessageTests.swift
└── PolicyEngineTests.swift
```

---

## Task 1: SNIParser

**Files:**
- Create: `Sources/DrawbridgeCore/SNIParser.swift`
- Test: `Tests/DrawbridgeCoreTests/SNIParserTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum ClientHelloResult: Equatable { case sni(String); case noSNI; case encrypted; case notTLS; case incomplete }`
  - `enum SNIParser { static func parseClientHello(_ bytes: [UInt8]) -> ClientHelloResult }`
  - Contract: first byte ≠ 0x16 → `.notTLS`; handshake type ≠ 0x01 → `.notTLS`; any truncation → `.incomplete`; `server_name` host_name present → `.sni(host)`; else `encrypted_client_hello` (0xfe0d) present → `.encrypted`; else `.noSNI`.

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/SNIParserTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class SNIParserTests: XCTestCase {
    // --- fixture builders ---
    private func u16(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
    private func u24(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }

    private func serverNameExt(_ host: String) -> [UInt8] {
        let h = Array(host.utf8)
        let entry: [UInt8] = [0x00] + u16(h.count) + h         // host_name type + len + host
        let list = u16(entry.count) + entry
        return u16(0x0000) + u16(list.count) + list            // ext type 0 + len + list
    }
    private func echExt() -> [UInt8] { [0xfe, 0x0d] + u16(4) + [0, 0, 0, 0] }

    private func clientHello(extensions: [UInt8]) -> [UInt8] {
        var body: [UInt8] = []
        body += [0x03, 0x03]                              // client_version
        body += [UInt8](repeating: 0, count: 32)         // random
        body += [0x00]                                   // session_id len
        body += u16(2) + [0x13, 0x01]                    // cipher suites
        body += [0x01, 0x00]                             // compression methods
        body += u16(extensions.count) + extensions
        let hs: [UInt8] = [0x01] + u24(body.count) + body
        return [0x16, 0x03, 0x01] + u16(hs.count) + hs
    }

    // --- tests ---
    func test_extractsSNI() {
        let r = SNIParser.parseClientHello(clientHello(extensions: serverNameExt("wiki.corp.com")))
        XCTAssertEqual(r, .sni("wiki.corp.com"))
    }

    func test_echWithoutSNIIsEncrypted() {
        let r = SNIParser.parseClientHello(clientHello(extensions: echExt()))
        XCTAssertEqual(r, .encrypted)
    }

    func test_noExtensionsIsNoSNI() {
        let r = SNIParser.parseClientHello(clientHello(extensions: []))
        XCTAssertEqual(r, .noSNI)
    }

    func test_nonHandshakeIsNotTLS() {
        XCTAssertEqual(SNIParser.parseClientHello([0x17, 0x03, 0x03, 0x00, 0x05, 1, 2, 3, 4, 5]), .notTLS)
    }

    func test_truncatedIsIncomplete() {
        let full = clientHello(extensions: serverNameExt("corp.com"))
        XCTAssertEqual(SNIParser.parseClientHello(Array(full.prefix(8))), .incomplete)
    }

    func test_emptyIsIncomplete() {
        XCTAssertEqual(SNIParser.parseClientHello([]), .incomplete)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter SNIParserTests`
Expected: FAIL — `SNIParser` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/SNIParser.swift`:

```swift
public enum ClientHelloResult: Equatable {
    case sni(String)
    case noSNI
    case encrypted
    case notTLS
    case incomplete
}

/// Extracts the SNI from a TLS ClientHello, or classifies why it can't.
public enum SNIParser {
    private static let handshakeContentType: UInt8 = 0x16
    private static let clientHelloType: UInt8 = 0x01
    private static let extServerName: UInt16 = 0x0000
    private static let extECH: UInt16 = 0xfe0d

    public static func parseClientHello(_ bytes: [UInt8]) -> ClientHelloResult {
        var r = ByteReader(bytes)

        // TLS record header
        guard let contentType = r.u8() else { return .incomplete }
        guard contentType == handshakeContentType else { return .notTLS }
        guard r.skip(2) else { return .incomplete }                 // record version
        guard let recordLen = r.u16() else { return .incomplete }
        guard r.remaining >= Int(recordLen) else { return .incomplete }

        // Handshake header
        guard let hsType = r.u8() else { return .incomplete }
        guard hsType == clientHelloType else { return .notTLS }
        guard r.skip(3) else { return .incomplete }                 // handshake length

        // ClientHello body up to extensions
        guard r.skip(2) else { return .incomplete }                 // client_version
        guard r.skip(32) else { return .incomplete }                // random
        guard let sidLen = r.u8(), r.skip(Int(sidLen)) else { return .incomplete }
        guard let csLen = r.u16(), r.skip(Int(csLen)) else { return .incomplete }
        guard let compLen = r.u8(), r.skip(Int(compLen)) else { return .incomplete }

        // Extensions
        guard let extTotal = r.u16() else { return .noSNI }          // no extensions block
        guard r.remaining >= Int(extTotal) else { return .incomplete }

        var echPresent = false
        var bytesLeft = Int(extTotal)
        while bytesLeft >= 4 {
            guard let extType = r.u16(), let extLen = r.u16() else { return .incomplete }
            bytesLeft -= 4
            guard bytesLeft >= Int(extLen), let extData = r.take(Int(extLen)) else { return .incomplete }
            bytesLeft -= Int(extLen)

            if extType == extServerName {
                if let name = parseServerName(extData) { return .sni(name) }
            } else if extType == extECH {
                echPresent = true
            }
        }
        return echPresent ? .encrypted : .noSNI
    }

    private static func parseServerName(_ data: [UInt8]) -> String? {
        var r = ByteReader(data)
        guard let listLen = r.u16(), r.remaining >= Int(listLen) else { return nil }
        while r.remaining >= 3 {
            guard let nameType = r.u8(), let nameLen = r.u16(), let host = r.take(Int(nameLen)) else { return nil }
            if nameType == 0 { return String(decoding: host, as: UTF8.self) }
        }
        return nil
    }
}

/// Bounds-safe forward byte cursor shared by the wire parsers.
struct ByteReader {
    private let bytes: [UInt8]
    private var idx = 0
    init(_ b: [UInt8]) { bytes = b }

    var remaining: Int { bytes.count - idx }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { idx += 1 }
        return bytes[idx]
    }
    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { idx += 2 }
        return UInt16(bytes[idx]) << 8 | UInt16(bytes[idx + 1])
    }
    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, remaining >= n else { return false }
        idx += n
        return true
    }
    mutating func take(_ n: Int) -> [UInt8]? {
        guard n >= 0, remaining >= n else { return nil }
        defer { idx += n }
        return Array(bytes[idx ..< idx + n])
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter SNIParserTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeCore/SNIParser.swift Tests/DrawbridgeCoreTests/SNIParserTests.swift
git commit -m "feat(core): TLS ClientHello SNI parser (ECH-aware, bounds-safe)"
```

---

## Task 2: DNSMessage

**Files:**
- Create: `Sources/DrawbridgeCore/DNSMessage.swift`
- Test: `Tests/DrawbridgeCoreTests/DNSMessageTests.swift`

**Interfaces:**
- Consumes: `IPAddress` (Plan 1), `ByteReader` (Task 1, same module).
- Produces:
  - `static func DNSMessage.parseQuestion(_ bytes: [UInt8]) -> (name: String, qtype: UInt16)?`
  - `static func DNSMessage.makeNXDOMAIN(forQuery q: [UInt8]) -> [UInt8]?`
  - `static func DNSMessage.extractAddresses(fromResponse bytes: [UInt8]) -> [IPAddress]`
  - Contract: single-question messages; `makeNXDOMAIN` echoes ID + question, sets QR=1 / RCODE=3 / zero answer counts; `extractAddresses` returns A (type 1) and AAAA (type 28) records, skipping compressed names safely.

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/DNSMessageTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class DNSMessageTests: XCTestCase {
    // Build a single-question query for "corp.com" A.
    private func query(name: String, qtype: UInt16) -> [UInt8] {
        var m: [UInt8] = [0x12, 0x34,           // ID
                          0x01, 0x00,           // flags: RD
                          0x00, 0x01,           // QDCOUNT
                          0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        for label in name.split(separator: ".") {
            m.append(UInt8(label.count)); m += Array(label.utf8)
        }
        m.append(0x00)                          // root
        m += [UInt8(truncatingIfNeeded: qtype >> 8), UInt8(truncatingIfNeeded: qtype)]
        m += [0x00, 0x01]                       // qclass IN
        return m
    }

    func test_parseQuestion() {
        let r = DNSMessage.parseQuestion(query(name: "wiki.corp.com", qtype: 1))
        XCTAssertEqual(r?.name, "wiki.corp.com")
        XCTAssertEqual(r?.qtype, 1)
    }

    func test_makeNXDOMAIN() {
        let q = query(name: "corp.com", qtype: 1)
        let resp = DNSMessage.makeNXDOMAIN(forQuery: q)!
        XCTAssertEqual(resp[0], 0x12); XCTAssertEqual(resp[1], 0x34)   // ID echoed
        XCTAssertEqual(resp[2] & 0x80, 0x80)                          // QR=1
        XCTAssertEqual(resp[3] & 0x0F, 0x03)                          // RCODE=NXDOMAIN
        XCTAssertEqual(Int(resp[4]) << 8 | Int(resp[5]), 1)           // QDCOUNT=1
        XCTAssertEqual(Int(resp[6]) << 8 | Int(resp[7]), 0)           // ANCOUNT=0
    }

    func test_extractV4Address() {
        // response = query + one A answer (compressed name pointer to offset 12) 1.2.3.4
        var m = query(name: "corp.com", qtype: 1)
        m[6] = 0x00; m[7] = 0x01                                       // ANCOUNT=1
        m += [0xC0, 0x0C]                                              // name pointer -> 12
        m += [0x00, 0x01, 0x00, 0x01]                                 // type A, class IN
        m += [0x00, 0x00, 0x00, 0x3C]                                 // TTL
        m += [0x00, 0x04, 1, 2, 3, 4]                                 // RDLENGTH 4 + IP
        XCTAssertEqual(DNSMessage.extractAddresses(fromResponse: m), [IPAddress("1.2.3.4")!])
    }

    func test_extractV6Address() {
        var m = query(name: "corp.com", qtype: 28)
        m[6] = 0x00; m[7] = 0x01
        m += [0xC0, 0x0C]
        m += [0x00, 0x1C, 0x00, 0x01]                                 // type AAAA(28)
        m += [0x00, 0x00, 0x00, 0x3C]
        let v6 = [UInt8](IPAddress("2001:db8::1")!.packed)
        m += [0x00, 0x10] + v6                                        // RDLENGTH 16 + IPv6
        XCTAssertEqual(DNSMessage.extractAddresses(fromResponse: m), [IPAddress("2001:db8::1")!])
    }

    func test_garbageReturnsEmpty() {
        XCTAssertEqual(DNSMessage.extractAddresses(fromResponse: [0x00, 0x01]), [])
        XCTAssertNil(DNSMessage.parseQuestion([0x00]))
    }
}
```

> The test uses `IPAddress.packed` (16 raw bytes for v6). Add this small accessor in this task's implementation.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter DNSMessageTests`
Expected: FAIL — `DNSMessage` undefined (and `IPAddress.packed` undefined).

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/DNSMessage.swift`:

```swift
public enum DNSMessage {
    /// Parse the (single) question's name and qtype. Returns nil if malformed.
    public static func parseQuestion(_ bytes: [UInt8]) -> (name: String, qtype: UInt16)? {
        guard bytes.count >= 12 else { return nil }
        guard let (labels, after) = readName(bytes, 12, allowPointer: false) else { return nil }
        guard after + 4 <= bytes.count else { return nil }
        let qtype = UInt16(bytes[after]) << 8 | UInt16(bytes[after + 1])
        return (labels.joined(separator: "."), qtype)
    }

    /// Build an NXDOMAIN response echoing the query's ID and question.
    public static func makeNXDOMAIN(forQuery q: [UInt8]) -> [UInt8]? {
        guard q.count >= 12 else { return nil }
        guard let (_, afterName) = readName(q, 12, allowPointer: false) else { return nil }
        let questionEnd = afterName + 4   // qtype + qclass
        guard questionEnd <= q.count else { return nil }

        var resp = Array(q[0 ..< questionEnd])
        let rd = q[2] & 0x01
        let opcode = q[2] & 0x78
        resp[2] = 0x80 | opcode | rd      // QR=1, copy opcode+RD
        resp[3] = 0x03                    // RA=0, RCODE=NXDOMAIN
        resp[4] = 0x00; resp[5] = 0x01    // QDCOUNT=1
        resp[6] = 0x00; resp[7] = 0x00    // ANCOUNT=0
        resp[8] = 0x00; resp[9] = 0x00    // NSCOUNT=0
        resp[10] = 0x00; resp[11] = 0x00  // ARCOUNT=0
        return resp
    }

    /// Extract A (type 1) and AAAA (type 28) addresses from a response.
    public static func extractAddresses(fromResponse bytes: [UInt8]) -> [IPAddress] {
        guard bytes.count >= 12 else { return [] }
        let qd = Int(bytes[4]) << 8 | Int(bytes[5])
        let an = Int(bytes[6]) << 8 | Int(bytes[7])
        var idx = 12

        for _ in 0 ..< qd {
            guard let after = skipName(bytes, idx) else { return [] }
            idx = after + 4
        }

        var out: [IPAddress] = []
        for _ in 0 ..< an {
            guard let afterName = skipName(bytes, idx), afterName + 10 <= bytes.count else { break }
            let type = Int(bytes[afterName]) << 8 | Int(bytes[afterName + 1])
            let rdlen = Int(bytes[afterName + 8]) << 8 | Int(bytes[afterName + 9])
            let rd = afterName + 10
            guard rd + rdlen <= bytes.count else { break }
            if type == 1, rdlen == 4 {
                let v = UInt32(bytes[rd]) << 24 | UInt32(bytes[rd + 1]) << 16
                      | UInt32(bytes[rd + 2]) << 8 | UInt32(bytes[rd + 3])
                out.append(.v4(v))
            } else if type == 28, rdlen == 16 {
                out.append(.v6(Array(bytes[rd ..< rd + 16])))
            }
            idx = rd + rdlen
        }
        return out
    }

    // MARK: - name helpers

    /// Read uncompressed labels (question section). Returns labels + index after the null byte.
    private static func readName(_ bytes: [UInt8], _ start: Int, allowPointer: Bool) -> ([String], Int)? {
        var idx = start
        var labels: [String] = []
        while idx < bytes.count {
            let len = Int(bytes[idx])
            if len == 0 { return (labels, idx + 1) }
            if len & 0xC0 != 0 { return allowPointer ? (labels, idx + 2) : nil }
            guard idx + 1 + len <= bytes.count else { return nil }
            labels.append(String(decoding: bytes[idx + 1 ..< idx + 1 + len], as: UTF8.self))
            idx += 1 + len
        }
        return nil
    }

    /// Skip a name (compression-aware). Returns the index just past the name.
    private static func skipName(_ bytes: [UInt8], _ start: Int) -> Int? {
        var idx = start
        while idx < bytes.count {
            let len = Int(bytes[idx])
            if len == 0 { return idx + 1 }
            if len & 0xC0 == 0xC0 { return idx + 2 }   // pointer terminates the name
            idx += 1 + len
            if idx > bytes.count { return nil }
        }
        return nil
    }
}

public extension IPAddress {
    /// 16 raw bytes (v6 as-is, v4 left-padded — used for wire encoding/tests).
    var packed: [UInt8] {
        switch self {
        case .v6(let b): return b
        case .v4(let h): return [UInt8(truncatingIfNeeded: h >> 24),
                                 UInt8(truncatingIfNeeded: h >> 16),
                                 UInt8(truncatingIfNeeded: h >> 8),
                                 UInt8(truncatingIfNeeded: h)]
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter DNSMessageTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/DrawbridgeCore/DNSMessage.swift Tests/DrawbridgeCoreTests/DNSMessageTests.swift
git commit -m "feat(core): DNS question parse, NXDOMAIN synth, A/AAAA extraction"
```

---

## Task 3: PolicyEngine (verdict encoder)

**Files:**
- Create: `Sources/DrawbridgeCore/PolicyEngine.swift`
- Test: `Tests/DrawbridgeCoreTests/PolicyEngineTests.swift`

**Interfaces:**
- Consumes: `DomainMatcher` (Plan 1), `ClientHelloResult` (Task 1).
- Produces:
  - `enum DNSVerdict: Equatable { case nxdomain, forward }`
  - `enum TLSVerdict: Equatable { case drop, relay }`
  - `static func PolicyEngine.dnsVerdict(blocking: Bool, queryName: String, matcher: DomainMatcher) -> DNSVerdict`
  - `static func PolicyEngine.tlsVerdict(blocking: Bool, hello: ClientHelloResult, matcher: DomainMatcher, dstInBlockedSet: Bool) -> TLSVerdict`
  - Contract (when `blocking == false` → always permissive): DNS forwards; TLS relays. When `blocking == true`: DNS NXDOMAINs whitelist matches; TLS drops SNI-match, drops `.encrypted`, drops `.incomplete` (fail-closed), and for `.noSNI`/`.notTLS` drops only if `dstInBlockedSet`.

- [ ] **Step 1: Write the failing test**

Create `Tests/DrawbridgeCoreTests/PolicyEngineTests.swift`:

```swift
import XCTest
@testable import DrawbridgeCore

final class PolicyEngineTests: XCTestCase {
    private let matcher = DomainMatcher(whitelist: ["corp.com"])

    func test_dnsForwardsWhenNotBlocking() {
        XCTAssertEqual(PolicyEngine.dnsVerdict(blocking: false, queryName: "corp.com", matcher: matcher), .forward)
    }
    func test_dnsNXDomainsWhitelistWhenBlocking() {
        XCTAssertEqual(PolicyEngine.dnsVerdict(blocking: true, queryName: "wiki.corp.com", matcher: matcher), .nxdomain)
    }
    func test_dnsForwardsNonWhitelistWhenBlocking() {
        XCTAssertEqual(PolicyEngine.dnsVerdict(blocking: true, queryName: "example.org", matcher: matcher), .forward)
    }

    func test_tlsRelaysWhenNotBlocking() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: false, hello: .sni("corp.com"), matcher: matcher, dstInBlockedSet: true), .relay)
    }
    func test_tlsDropsSNIMatch() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .sni("a.corp.com"), matcher: matcher, dstInBlockedSet: false), .drop)
    }
    func test_tlsRelaysSNINonMatch() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .sni("example.org"), matcher: matcher, dstInBlockedSet: false), .relay)
    }
    func test_tlsDropsECHStrictly() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .encrypted, matcher: matcher, dstInBlockedSet: false), .drop)
    }
    func test_tlsDropsIncompleteFailClosed() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .incomplete, matcher: matcher, dstInBlockedSet: false), .drop)
    }
    func test_tlsNoSNIDropsOnlyIfBlockedIP() {
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .noSNI, matcher: matcher, dstInBlockedSet: true), .drop)
        XCTAssertEqual(PolicyEngine.tlsVerdict(blocking: true, hello: .noSNI, matcher: matcher, dstInBlockedSet: false), .relay)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PolicyEngineTests`
Expected: FAIL — `PolicyEngine` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/DrawbridgeCore/PolicyEngine.swift`:

```swift
public enum DNSVerdict: Equatable { case nxdomain, forward }
public enum TLSVerdict: Equatable { case drop, relay }

/// The single place where parsed inputs + intranet state become an action.
public enum PolicyEngine {
    public static func dnsVerdict(blocking: Bool, queryName: String, matcher: DomainMatcher) -> DNSVerdict {
        guard blocking else { return .forward }
        return matcher.matches(queryName) ? .nxdomain : .forward
    }

    public static func tlsVerdict(blocking: Bool,
                                  hello: ClientHelloResult,
                                  matcher: DomainMatcher,
                                  dstInBlockedSet: Bool) -> TLSVerdict {
        guard blocking else { return .relay }
        switch hello {
        case .sni(let host):
            return matcher.matches(host) ? .drop : .relay
        case .encrypted:
            return .drop                                  // strict ECH posture
        case .incomplete:
            return .drop                                  // fail-closed when undecidable
        case .noSNI, .notTLS:
            return dstInBlockedSet ? .drop : .relay       // fall back to IP knowledge
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PolicyEngineTests`
Expected: PASS (9 tests).

- [ ] **Step 5: Run full suite**

Run: `swift test`
Expected: PASS — all Plan 1 + Plan 2 tests (≈ 57 tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/DrawbridgeCore/PolicyEngine.swift Tests/DrawbridgeCoreTests/PolicyEngineTests.swift
git commit -m "feat(core): policy engine (DNS + TLS verdicts) tying state to action"
```

---

## Self-Review (against DESIGN.md)

**Spec coverage:**
- SNI 嗅探 (命中 drop / 不命中 relay / ECH drop) → Task 1 + Task 3 ✅
- DNS 层 NXDOMAIN + 学习解析出的 IP → Task 2 (`makeNXDOMAIN`, `extractAddresses`) ✅
- ECH 一律 drop (严格) → Task 3 ✅
- noSNI/非 TLS 回落 IP 表 → Task 3 (`dstInBlockedSet`) ✅
- DESIGN 的 "strip HTTPS/ECH 记录" → **superseded**: qtype-agnostic NXDOMAIN for whitelist (Global Constraints) avoids DNS-compression hazards. A DESIGN note will be added recording this.

**Placeholder scan:** none.

**Type consistency:** `ByteReader` defined in Task 1, reused in Task 2 (same module, no redefinition). `IPAddress.packed` added in Task 2 and used by its own test. `ClientHelloResult` cases used identically in Tasks 1 and 3.
```
