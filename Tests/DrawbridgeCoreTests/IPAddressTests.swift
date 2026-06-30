import Testing
@testable import DrawbridgeCore

struct IPAddressTests {
    @Test func parseV4() {
        #expect(IPAddress("1.2.3.4") == IPAddress("1.2.3.4"))
        #expect(IPAddress("255.255.255.255") != nil)
    }

    @Test func parseV6() {
        #expect(IPAddress("2001:db8::1") != nil)
        #expect(IPAddress("::1") != nil)
    }

    @Test func rejectsGarbage() {
        #expect(IPAddress("not-an-ip") == nil)
        #expect(IPAddress("999.1.1.1") == nil)
        #expect(IPAddress("") == nil)
    }

    @Test func v4Presentation() {
        #expect(IPAddress("1.2.3.4")?.presentation == "1.2.3.4")
    }

    @Test func v4ExpandsTo24() {
        let c = IPAddress("1.2.3.4")!.cidr()
        #expect(c.prefixLength == 24)
        #expect(c.description == "1.2.3.0/24")
    }

    @Test func v6ExpandsTo64() {
        let c = IPAddress("2001:db8:0:0:dead:beef:1:2")!.cidr()
        #expect(c.prefixLength == 64)
        #expect(c.description == "2001:db8::/64")
    }

    @Test func accumulateDedupesByPrefix() {
        var set = AccumulatedIPSet()
        let first = set.add(IPAddress("1.2.3.4")!)     // newly added
        let dup = set.add(IPAddress("1.2.3.99")!)      // same /24 → not new
        let third = set.add(IPAddress("9.9.9.9")!)
        #expect(first)
        #expect(!dup)
        #expect(third)
        #expect(set.sortedCIDRs().count == 2)
    }

    @Test func membershipByPrefix() {
        var set = AccumulatedIPSet()
        _ = set.add(IPAddress("1.2.3.4")!)
        #expect(set.contains(IPAddress("1.2.3.250")!)) // same /24
        #expect(!set.contains(IPAddress("1.2.4.1")!))
    }

    @Test func sortedCIDRsDeterministicOrder() {
        var set = AccumulatedIPSet()
        _ = set.add(IPAddress("9.9.9.9")!)
        _ = set.add(IPAddress("1.2.3.4")!)
        #expect(set.sortedCIDRs().map { $0.description } == ["1.2.3.0/24", "9.9.9.0/24"])
    }
}
