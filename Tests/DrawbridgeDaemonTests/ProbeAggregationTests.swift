import Testing
@testable import DrawbridgeDaemon
import DrawbridgeCore

struct ProbeAggregationTests {
    private let eps = [ProbeEndpoint(host: "10.0.0.1", port: 443),
                       ProbeEndpoint(host: "10.0.0.2", port: 8443)]

    @Test func anyReachableTrueIfOneSucceeds() {
        #expect(IntranetProber.anyReachable(eps, timeoutMs: 100) { host, _, _ in host == "10.0.0.2" })
    }
    @Test func anyReachableFalseIfAllFail() {
        #expect(!IntranetProber.anyReachable(eps, timeoutMs: 100) { _, _, _ in false })
    }
    @Test func emptyEndpointsIsFalse() {
        #expect(!IntranetProber.anyReachable([], timeoutMs: 100) { _, _, _ in true })
    }
}
