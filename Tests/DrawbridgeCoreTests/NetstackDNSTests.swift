import Testing
@testable import DrawbridgeCore

struct NetstackDNSTests {
    private func dnsQuery(name: String) -> [UInt8] {
        var m: [UInt8] = [0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") { m.append(UInt8(label.count)); m += Array(label.utf8) }
        m += [0x00, 0x00, 0x01, 0x00, 0x01]
        return m
    }
    private func dnsQueryPacket(name: String) -> [UInt8] {
        Netstack.buildIPv4UDP(src: IPAddress("10.0.0.9")!.h!, dst: IPAddress("8.8.8.8")!.h!,
                              srcPort: 55000, dstPort: 53, payload: dnsQuery(name: name))
    }

    @Test func udpBuilderRoundTrips() throws {
        let pkt = Netstack.buildIPv4UDP(src: IPAddress("1.1.1.1")!.h!, dst: IPAddress("2.2.2.2")!.h!,
                                        srcPort: 5353, dstPort: 53, payload: [0xDE, 0xAD])
        let ip = try #require(IPPacket(pkt))
        #expect(ip.proto == IPPacket.protoUDP)
        let udp = try #require(UDPDatagram(pkt, ip.payloadRange))
        #expect(udp.sourcePort == 5353 && udp.destPort == 53)
        #expect(Array(pkt[udp.payloadRange]) == [0xDE, 0xAD])
    }

    @Test func dnsBlockResponseForWhitelist() throws {
        let pkt = dnsQueryPacket(name: "wiki.corp.com")
        let resp = try #require(Netstack.dnsBlockResponseV4(packet: pkt, blocking: true,
                                                            matcher: DomainMatcher(whitelist: ["corp.com"])))
        let ip = try #require(IPPacket(resp))
        #expect(ip.source == IPAddress("8.8.8.8"))          // response comes back from the resolver addr
        #expect(ip.destination == IPAddress("10.0.0.9"))
        let udp = try #require(UDPDatagram(resp, ip.payloadRange))
        #expect(udp.sourcePort == 53 && udp.destPort == 55000)
        let dns = Array(resp[udp.payloadRange])
        #expect(dns[3] & 0x0F == 0x03)                       // RCODE = NXDOMAIN
    }

    @Test func dnsForwardsNonWhitelist() {
        let pkt = dnsQueryPacket(name: "example.org")
        #expect(Netstack.dnsBlockResponseV4(packet: pkt, blocking: true,
                                            matcher: DomainMatcher(whitelist: ["corp.com"])) == nil)
    }

    @Test func dnsForwardsWhenNotBlocking() {
        let pkt = dnsQueryPacket(name: "wiki.corp.com")
        #expect(Netstack.dnsBlockResponseV4(packet: pkt, blocking: false,
                                            matcher: DomainMatcher(whitelist: ["corp.com"])) == nil)
    }
}

private extension IPAddress {
    var h: UInt32? { if case .v4(let x) = self { return x } else { return nil } }
}
