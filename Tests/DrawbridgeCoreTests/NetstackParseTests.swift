import Testing
@testable import DrawbridgeCore

struct NetstackParseTests {
    // Build an IPv4 + TCP SYN packet from 1.2.3.4:12345 → 93.184.216.34:443.
    private func v4TCPSyn(payload: [UInt8] = []) -> [UInt8] {
        var tcp: [UInt8] = []
        tcp += [0x30, 0x39]                       // src port 12345
        tcp += [0x01, 0xBB]                       // dst port 443
        tcp += [0, 0, 0, 1]                       // seq
        tcp += [0, 0, 0, 0]                       // ack
        tcp += [0x50, 0x02]                       // data offset 5*4=20, flags SYN
        tcp += [0xFF, 0xFF]                       // window
        tcp += [0, 0, 0, 0]                       // checksum + urgent
        tcp += payload
        var ip: [UInt8] = [0x45, 0x00]            // v4, IHL 5
        let total = 20 + tcp.count
        ip += [UInt8(total >> 8), UInt8(total & 0xff)]
        ip += [0, 0, 0, 0, 0x40]                  // id, flags/frag, TTL
        ip += [0x06]                              // protocol TCP
        ip += [0, 0]                              // checksum
        ip += [1, 2, 3, 4]                        // src
        ip += [93, 184, 216, 34]                  // dst
        ip += tcp
        return ip
    }

    @Test func parsesV4TCPDestination() throws {
        let pkt = v4TCPSyn()
        let ip = try #require(IPPacket(pkt))
        #expect(ip.version == .v4)
        #expect(ip.proto == IPPacket.protoTCP)
        #expect(ip.destination == IPAddress("93.184.216.34"))
        let tcp = try #require(TCPSegment(pkt, ip.payloadRange))
        #expect(tcp.destPort == 443)
        #expect(tcp.sourcePort == 12345)
        #expect(tcp.isSYN)
        #expect(!tcp.isACK)
    }

    @Test func extractsTCPPayload() throws {
        let pkt = v4TCPSyn(payload: [0x16, 0x03, 0x01])   // pretend TLS record start
        let ip = try #require(IPPacket(pkt))
        let tcp = try #require(TCPSegment(pkt, ip.payloadRange))
        #expect(Array(pkt[tcp.payloadRange]) == [0x16, 0x03, 0x01])
    }

    @Test func parsesV6Header() throws {
        var ip: [UInt8] = [0x60, 0, 0, 0]         // v6
        ip += [0x00, 0x14]                        // payload length 20
        ip += [0x06, 0x40]                        // next header TCP, hop limit
        ip += Array(IPAddress("2001:db8::1")!.packed)   // src
        ip += Array(IPAddress("2001:db8::2")!.packed)   // dst
        ip += [0x30, 0x39, 0x01, 0xBB, 0,0,0,1, 0,0,0,0, 0x50, 0x02, 0xFF,0xFF, 0,0,0,0]  // TCP
        let p = try #require(IPPacket(ip))
        #expect(p.version == .v6)
        #expect(p.proto == IPPacket.protoTCP)
        #expect(p.destination == IPAddress("2001:db8::2"))
        let tcp = try #require(TCPSegment(ip, p.payloadRange))
        #expect(tcp.destPort == 443)
    }

    @Test func rejectsGarbage() {
        #expect(IPPacket([]) == nil)
        #expect(IPPacket([0x45]) == nil)          // v4 claim but too short
        #expect(IPPacket([0x00, 0x00, 0x00]) == nil)  // bad version
    }
}
