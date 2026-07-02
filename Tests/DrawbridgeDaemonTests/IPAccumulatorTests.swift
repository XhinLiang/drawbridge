import Testing
@testable import DrawbridgeDaemon
import DrawbridgeCore

struct IPAccumulatorTests {
    @Test func updateConfigReplacesWhitelistAndRefreshesPrefixes() {
        var cfg = DrawbridgeConfig()
        let acc = IPAccumulator(config: cfg, resolver: { host in
            host == "baidu.com" ? [IPAddress("1.2.3.4")!] : []
        }, onTableChanged: { _ in })

        acc.refreshNow()
        #expect(acc.currentCIDRs.isEmpty)

        cfg.whitelist = ["baidu.com"]
        acc.updateConfig(cfg)

        #expect(acc.currentCIDRs.map { $0.description } == ["1.2.3.0/24"])
    }

    @Test func staticCIDREntriesSkipResolutionAndBlockDirectly() {
        var cfg = DrawbridgeConfig()
        cfg.whitelist = ["10.9.0.0/16", "baidu.com", "8.8.8.8"]
        var resolvedNames: [String] = []
        let acc = IPAccumulator(config: cfg, resolver: { host in
            resolvedNames.append(host)
            return host == "baidu.com" ? [IPAddress("1.2.3.4")!] : []
        }, onTableChanged: { _ in })

        acc.refreshNow()

        #expect(acc.currentCIDRs.map { $0.description } ==
                ["1.2.3.0/24", "10.9.0.0/16", "8.8.8.8/32"])
        #expect(resolvedNames == ["baidu.com"])   // CIDR/IP entries never hit DNS
    }
}
