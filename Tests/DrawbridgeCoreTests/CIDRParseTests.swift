import Testing
@testable import DrawbridgeCore

struct CIDRParseTests {
    @Test func parsesV4Prefix() {
        #expect(CIDR("10.0.0.0/8")?.description == "10.0.0.0/8")
        #expect(CIDR("110.242.68.0/24")?.description == "110.242.68.0/24")
    }

    @Test func masksHostBits() {
        #expect(CIDR("10.1.2.3/16")?.description == "10.1.0.0/16")
        #expect(CIDR("1.2.3.4/0")?.description == "0.0.0.0/0")
    }

    @Test func bareIPBecomesHostPrefix() {
        #expect(CIDR("1.2.3.4")?.description == "1.2.3.4/32")
        #expect(CIDR("2001:db8::1")?.description == "2001:db8::1/128")
    }

    @Test func parsesV6PrefixAndMasks() {
        #expect(CIDR("2001:db8::/32")?.description == "2001:db8::/32")
        #expect(CIDR("2001:db8::1/32")?.description == "2001:db8::/32")
    }

    @Test func rejectsGarbage() {
        #expect(CIDR("baidu.com") == nil)
        #expect(CIDR("1.2.3.4/33") == nil)
        #expect(CIDR("2001:db8::/129") == nil)
        #expect(CIDR("1.2.3.4/") == nil)
        #expect(CIDR("/24") == nil)
        #expect(CIDR("1.2.3.4/8/9") == nil)
        #expect(CIDR("") == nil)
    }

    @Test func accumulatedSetTakesExplicitPrefixes() {
        var set = AccumulatedIPSet()
        let added = set.add(CIDR("10.9.0.0/16")!)
        let addedAgain = set.add(CIDR("10.9.1.2/16")!)   // same masked prefix
        #expect(added)
        #expect(!addedAgain)
        #expect(set.sortedCIDRs().map { $0.description } == ["10.9.0.0/16"])
    }

    @Test func validateAcceptsMixedEntries() {
        var c = DrawbridgeConfig()
        c.whitelist = ["baidu.com", "10.0.0.0/8", "1.2.3.4"]
        c.probeEndpoints = [ProbeEndpoint(host: "10.0.0.1", port: 80)]
        #expect(c.validate().isEmpty)
    }

    @Test func validateStillRejectsGarbageEntries() {
        var c = DrawbridgeConfig()
        c.whitelist = ["1.2.3.4/99"]
        c.probeEndpoints = [ProbeEndpoint(host: "10.0.0.1", port: 80)]
        #expect(c.validate() == [.invalidDomain("1.2.3.4/99")])
    }

    @Test func configClassifiesEntries() {
        var c = DrawbridgeConfig()
        c.whitelist = ["baidu.com", "10.0.0.0/8", "1.2.3.4"]
        #expect(c.domainEntries == ["baidu.com"])
        #expect(c.staticCIDRs.map { $0.description } == ["10.0.0.0/8", "1.2.3.4/32"])
    }
}
