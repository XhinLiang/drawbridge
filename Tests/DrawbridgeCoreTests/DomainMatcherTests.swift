import Testing
@testable import DrawbridgeCore

struct DomainMatcherTests {
    @Test func emptyWhitelistMatchesNothing() {
        #expect(!DomainMatcher(whitelist: []).matches("corp.com"))
    }

    @Test func exactMatch() {
        #expect(DomainMatcher(whitelist: ["corp.com"]).matches("corp.com"))
    }

    @Test func subdomainMatches() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        #expect(m.matches("wiki.corp.com"))
        #expect(m.matches("a.b.corp.com"))
    }

    @Test func siblingSuffixDoesNotMatch() {
        let m = DomainMatcher(whitelist: ["corp.com"])
        #expect(!m.matches("evilcorp.com"))
        #expect(!m.matches("notcorp.com"))
    }

    @Test func caseInsensitiveAndTrailingDot() {
        #expect(DomainMatcher(whitelist: ["Corp.COM"]).matches("WIKI.corp.com."))
    }

    @Test func unrelatedDomainDoesNotMatch() {
        #expect(!DomainMatcher(whitelist: ["corp.com"]).matches("example.org"))
    }
}
