import Testing
import Foundation
@testable import DrawbridgeCore

struct ConfigTests {
    private func validConfig() -> DrawbridgeConfig {
        DrawbridgeConfig(
            whitelist: ["corp.com", "internal.example.io"],
            probeEndpoints: [ProbeEndpoint(host: "10.0.0.1", port: 443)]
        )
    }

    @Test func validConfigHasNoErrors() {
        #expect(validConfig().validate().isEmpty)
    }

    @Test func emptyWhitelistIsAllowed() {
        var c = validConfig()
        c.whitelist = []
        #expect(c.validate().isEmpty)
    }

    @Test func invalidDomainReported() {
        var c = validConfig()
        c.whitelist = ["corp.com", "not_a domain!"]
        #expect(c.validate().contains(.invalidDomain("not_a domain!")))
    }

    @Test func probeHostMustBeIPLiteral() {
        var c = validConfig()
        c.probeEndpoints = [ProbeEndpoint(host: "gateway.corp.com", port: 443)]
        #expect(c.validate().contains(.invalidProbeHost("gateway.corp.com")))
    }

    @Test func probePortZeroReported() {
        var c = validConfig()
        c.probeEndpoints = [ProbeEndpoint(host: "10.0.0.1", port: 0)]
        #expect(c.validate().contains(.invalidProbePort("10.0.0.1:0")))
    }

    @Test func noProbeEndpointsReported() {
        var c = validConfig()
        c.probeEndpoints = []
        #expect(c.validate().contains(.noProbeEndpoints))
    }

    @Test func nonPositiveSettingReported() {
        var c = validConfig()
        c.probeIntervalSeconds = 0
        #expect(c.validate().contains(.invalidSetting("probeIntervalSeconds")))
    }

    @Test func jsonRoundTrip() throws {
        let c = validConfig()
        let data = try JSONEncoder().encode(c)
        let decoded = try JSONDecoder().decode(DrawbridgeConfig.self, from: data)
        #expect(decoded == c)
    }

    @Test func domainValidatorBoundaries() {
        #expect(DrawbridgeConfig.isValidDomain("a.b-c.example.com"))
        #expect(!DrawbridgeConfig.isValidDomain("singlelabel"))    // need >= 2 labels
        #expect(!DrawbridgeConfig.isValidDomain("-bad.example.com"))
        #expect(!DrawbridgeConfig.isValidDomain("bad-.example.com"))
        #expect(!DrawbridgeConfig.isValidDomain("white space.com"))
    }
}
