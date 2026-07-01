import Testing
@testable import DrawbridgeDaemon
import DrawbridgeCore
import Darwin

struct TunEngineTests {
    private func v4(_ s: String) -> UInt32 { if case .v4(let h) = IPAddress(s)! { return h } else { return 0 } }

    @Test func synToRoutedIPGetsRST() throws {
        let syn = Netstack.buildIPv4TCP(src: v4("1.2.3.4"), dst: v4("93.184.216.34"),
                                        srcPort: 44000, dstPort: 443, seq: 42, ack: 0, flags: 0x02)
        let reply = try #require(TunEngine.response(to: syn, blocking: true, matcher: DomainMatcher(whitelist: [])))
        let ip = try #require(IPPacket(reply))
        let tcp = try #require(TCPSegment(reply, ip.payloadRange))
        #expect(tcp.isRST)
        #expect(ip.destination == IPAddress("1.2.3.4"))   // RST goes back to the client
        #expect(tcp.ack == 43)                            // SYN seq + 1
    }

    @Test func notBlockingNoRST() {
        let syn = Netstack.buildIPv4TCP(src: v4("1.2.3.4"), dst: v4("5.6.7.8"),
                                        srcPort: 44000, dstPort: 443, seq: 1, ack: 0, flags: 0x02)
        #expect(TunEngine.response(to: syn, blocking: false, matcher: DomainMatcher(whitelist: [])) == nil)
    }

    @Test func nonSynIgnored() {
        let ackPkt = Netstack.buildIPv4TCP(src: v4("1.2.3.4"), dst: v4("5.6.7.8"),
                                           srcPort: 44000, dstPort: 443, seq: 1, ack: 2, flags: 0x10)
        #expect(TunEngine.response(to: ackPkt, blocking: true, matcher: DomainMatcher(whitelist: [])) == nil)
    }

    @Test func tunHeaderFramingV4() {
        #expect(TunDevice.header(UInt32(AF_INET)) == [0, 0, 0, 2])
    }
}
