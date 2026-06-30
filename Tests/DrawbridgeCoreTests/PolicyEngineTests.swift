import Testing
@testable import DrawbridgeCore

struct PolicyEngineTests {
    private let matcher = DomainMatcher(whitelist: ["corp.com"])

    @Test func dnsForwardsWhenNotBlocking() {
        #expect(PolicyEngine.dnsVerdict(blocking: false, queryName: "corp.com", matcher: matcher) == .forward)
    }
    @Test func dnsNXDomainsWhitelistWhenBlocking() {
        #expect(PolicyEngine.dnsVerdict(blocking: true, queryName: "wiki.corp.com", matcher: matcher) == .nxdomain)
    }
    @Test func dnsForwardsNonWhitelistWhenBlocking() {
        #expect(PolicyEngine.dnsVerdict(blocking: true, queryName: "example.org", matcher: matcher) == .forward)
    }

    @Test func tlsRelaysWhenNotBlocking() {
        #expect(PolicyEngine.tlsVerdict(blocking: false, hello: .sni("corp.com"), matcher: matcher, dstInBlockedSet: true) == .relay)
    }
    @Test func tlsDropsSNIMatch() {
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .sni("a.corp.com"), matcher: matcher, dstInBlockedSet: false) == .drop)
    }
    @Test func tlsRelaysSNINonMatch() {
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .sni("example.org"), matcher: matcher, dstInBlockedSet: false) == .relay)
    }
    @Test func tlsDropsECHStrictly() {
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .encrypted, matcher: matcher, dstInBlockedSet: false) == .drop)
    }
    @Test func tlsDropsIncompleteFailClosed() {
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .incomplete, matcher: matcher, dstInBlockedSet: false) == .drop)
    }
    @Test func tlsNoSNIDropsOnlyIfBlockedIP() {
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .noSNI, matcher: matcher, dstInBlockedSet: true) == .drop)
        #expect(PolicyEngine.tlsVerdict(blocking: true, hello: .noSNI, matcher: matcher, dstInBlockedSet: false) == .relay)
    }
}
