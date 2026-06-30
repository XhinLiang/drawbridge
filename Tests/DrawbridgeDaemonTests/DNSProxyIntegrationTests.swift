import Testing
import Foundation
import Darwin
@testable import DrawbridgeDaemon
import DrawbridgeCore

/// End-to-end functional test of the live DNS interception path — no pf/root.
/// Sends a real UDP query to a running DNSProxy and checks the on-the-wire reply.
struct DNSProxyIntegrationTests {

    // Build a single-question A/other query for `name`.
    private func query(name: String, qtype: UInt16, id: UInt16) -> [UInt8] {
        var m: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xff),
                          0x01, 0x00,           // flags: RD
                          0x00, 0x01,           // QDCOUNT
                          0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        for label in name.split(separator: ".") { m.append(UInt8(label.count)); m += Array(label.utf8) }
        m.append(0x00)
        m += [UInt8(qtype >> 8), UInt8(qtype & 0xff), 0x00, 0x01]
        return m
    }

    /// Send one datagram to 127.0.0.1:port and return the reply (nil on timeout).
    private func roundTrip(_ bytes: [UInt8], port: UInt16, timeoutSec: Int = 2) -> [UInt8]? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &a.sin_addr) }
        let sent = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return nil }
        return Array(buf[0..<n])
    }

    @Test func blockingReturnsNXDOMAINForWhitelistDomain() throws {
        let port: UInt16 = 0xDB01   // 56065, uncommon
        let proxy = DNSProxy(
            port: port, relayPortLow: 50000, relayPortHigh: 50099,
            stateProvider: { (true, DomainMatcher(whitelist: ["corp.com"])) },
            onLearnedIPs: { _ in }
        )
        proxy.start()
        defer { proxy.stop() }
        // brief readiness spin (no foreground sleep needed; bind is synchronous in start)
        var reply: [UInt8]?
        for attempt in 0..<3 {
            reply = roundTrip(query(name: "wiki.corp.com", qtype: 1, id: 0xABCD), port: port)
            if reply != nil || attempt == 2 { break }
        }
        let r = try #require(reply, "no reply from DNS proxy")
        #expect(r.count >= 12)
        #expect(r[0] == 0xAB && r[1] == 0xCD)     // ID echoed
        #expect(r[2] & 0x80 == 0x80)              // QR=1 (response)
        #expect(r[3] & 0x0F == 0x03)              // RCODE = NXDOMAIN  ← the block
    }

    @Test func blockingNXDOMAINsHTTPSRecordToo() throws {
        // qtype-agnostic: an HTTPS/SVCB (type 65) query for a whitelist domain is
        // also NXDOMAIN'd — this is how ECH key delivery is suppressed (ADR-aligned).
        let port: UInt16 = 0xDB05   // 56069
        let proxy = DNSProxy(
            port: port, relayPortLow: 50000, relayPortHigh: 50099,
            stateProvider: { (true, DomainMatcher(whitelist: ["corp.com"])) },
            onLearnedIPs: { _ in }
        )
        proxy.start()
        defer { proxy.stop() }
        var reply: [UInt8]?
        for attempt in 0..<3 {
            reply = roundTrip(query(name: "corp.com", qtype: 65, id: 0x1234), port: port)
            if reply != nil || attempt == 2 { break }
        }
        let r = try #require(reply, "no reply from DNS proxy")
        #expect(r[3] & 0x0F == 0x03)              // RCODE = NXDOMAIN for the HTTPS query
    }
}
