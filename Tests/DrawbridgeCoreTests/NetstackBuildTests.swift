import Testing
@testable import DrawbridgeCore

struct NetstackBuildTests {
    // A parsed packet whose header+checksum are self-consistent sums to 0.
    private func checksumValid(_ header: [UInt8]) -> Bool { Netstack.internetChecksum(header) == 0 }

    @Test func rstResponseSwapsEndpointsAndSetsFlags() throws {
        // incoming SYN 1.2.3.4:12345 → 93.184.216.34:443, seq=1000
        let syn = Netstack.buildIPv4TCP(src: IPAddress("1.2.3.4")!.v4!, dst: IPAddress("93.184.216.34")!.v4!,
                                        srcPort: 12345, dstPort: 443, seq: 1000, ack: 0, flags: 0x02)
        let ip = try #require(IPPacket(syn))
        let tcp = try #require(TCPSegment(syn, ip.payloadRange))

        let rst = try #require(Netstack.rstResponseV4(to: ip, tcp))
        let rIP = try #require(IPPacket(rst))
        let rTCP = try #require(TCPSegment(rst, rIP.payloadRange))

        #expect(rIP.source == IPAddress("93.184.216.34"))   // swapped
        #expect(rIP.destination == IPAddress("1.2.3.4"))
        #expect(rTCP.sourcePort == 443)
        #expect(rTCP.destPort == 12345)
        #expect(rTCP.isRST && rTCP.isACK)
        #expect(rTCP.ack == 1001)                            // SYN seq + 1
    }

    @Test func builtPacketsHaveValidChecksums() throws {
        let pkt = Netstack.buildIPv4TCP(src: IPAddress("10.0.0.1")!.v4!, dst: IPAddress("10.0.0.2")!.v4!,
                                        srcPort: 1, dstPort: 2, seq: 5, ack: 6, flags: 0x18, payload: [0xAA, 0xBB, 0xCC])
        // IP header (first 20 bytes) sums to zero when its own checksum is included.
        #expect(checksumValid(Array(pkt[0..<20])))
        // TCP checksum: pseudo-header + full segment sums to zero.
        let tcp = Array(pkt[20...])
        let pseudo: [UInt8] = [10,0,0,1, 10,0,0,2, 0x00, 0x06, UInt8(tcp.count >> 8), UInt8(tcp.count & 0xff)]
        #expect(checksumValid(pseudo + tcp))
    }

    @Test func synAckSetsFlags() throws {
        let syn = Netstack.buildIPv4TCP(src: IPAddress("1.2.3.4")!.v4!, dst: IPAddress("5.6.7.8")!.v4!,
                                        srcPort: 40000, dstPort: 443, seq: 77, ack: 0, flags: 0x02)
        let ip = try #require(IPPacket(syn))
        let tcp = try #require(TCPSegment(syn, ip.payloadRange))
        let sa = try #require(Netstack.synAckResponseV4(to: ip, tcp, seq: 9999))
        let saIP = try #require(IPPacket(sa)); let saTCP = try #require(TCPSegment(sa, saIP.payloadRange))
        #expect(saTCP.isSYN && saTCP.isACK)
        #expect(saTCP.ack == 78)
        #expect(saTCP.seq == 9999)
    }
}

private extension IPAddress {
    var v4: UInt32? { if case .v4(let h) = self { return h } else { return nil } }
}
