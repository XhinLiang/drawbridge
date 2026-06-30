import Testing
@testable import DrawbridgeCore

struct DNSMessageTests {
    // Build a single-question query for `name`/`qtype`.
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

    @Test func parseQuestionWorks() {
        let r = DNSMessage.parseQuestion(query(name: "wiki.corp.com", qtype: 1))
        #expect(r?.name == "wiki.corp.com")
        #expect(r?.qtype == 1)
    }

    @Test func makeNXDOMAINSetsFlags() {
        let q = query(name: "corp.com", qtype: 1)
        let resp = DNSMessage.makeNXDOMAIN(forQuery: q)!
        #expect(resp[0] == 0x12 && resp[1] == 0x34)           // ID echoed
        #expect(resp[2] & 0x80 == 0x80)                        // QR=1
        #expect(resp[3] & 0x0F == 0x03)                        // RCODE=NXDOMAIN
        #expect(Int(resp[4]) << 8 | Int(resp[5]) == 1)         // QDCOUNT=1
        #expect(Int(resp[6]) << 8 | Int(resp[7]) == 0)         // ANCOUNT=0
    }

    @Test func extractV4Address() {
        var m = query(name: "corp.com", qtype: 1)
        m[6] = 0x00; m[7] = 0x01                               // ANCOUNT=1
        m += [0xC0, 0x0C]                                      // name pointer -> 12
        m += [0x00, 0x01, 0x00, 0x01]                          // type A, class IN
        m += [0x00, 0x00, 0x00, 0x3C]                          // TTL
        m += [0x00, 0x04, 1, 2, 3, 4]                          // RDLENGTH 4 + IP
        #expect(DNSMessage.extractAddresses(fromResponse: m) == [IPAddress("1.2.3.4")!])
    }

    @Test func extractV6Address() {
        var m = query(name: "corp.com", qtype: 28)
        m[6] = 0x00; m[7] = 0x01
        m += [0xC0, 0x0C]
        m += [0x00, 0x1C, 0x00, 0x01]                          // type AAAA(28)
        m += [0x00, 0x00, 0x00, 0x3C]
        let v6 = IPAddress("2001:db8::1")!.packed
        m += [0x00, 0x10] + v6                                 // RDLENGTH 16 + IPv6
        #expect(DNSMessage.extractAddresses(fromResponse: m) == [IPAddress("2001:db8::1")!])
    }

    @Test func garbageReturnsEmpty() {
        #expect(DNSMessage.extractAddresses(fromResponse: [0x00, 0x01]) == [])
        #expect(DNSMessage.parseQuestion([0x00]) == nil)
    }
}
