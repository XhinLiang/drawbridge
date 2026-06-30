import Testing
@testable import DrawbridgeDaemon

struct CaptivePortalTests {
    @Test func successBodyIsOpen() {
        #expect(CaptivePortal.classify(httpStatus: 200, body: "<HTML><BODY>Success</BODY></HTML>") == .open)
    }
    @Test func redirectIsPortal() {
        #expect(CaptivePortal.classify(httpStatus: 302, body: nil) == .portal)
    }
    @Test func wrongBodyIsPortal() {
        #expect(CaptivePortal.classify(httpStatus: 200, body: "Please sign in") == .portal)
    }
    @Test func noResponseIsNoNetwork() {
        #expect(CaptivePortal.classify(httpStatus: nil, body: nil) == .noNetwork)
    }
}
