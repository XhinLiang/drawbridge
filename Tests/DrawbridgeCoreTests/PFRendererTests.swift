import Testing
@testable import DrawbridgeCore

struct PFRendererTests {
    private func input(blocking: Bool) -> PFRenderInput {
        PFRenderInput(
            blocking: blocking,
            daemonUID: 555,
            dnsProxyPort: 5353,
            sniProxyPort: 8443,
            blockedTableName: "drawbridge_blocked"
        )
    }

    @Test func notBlockingRendersEmptyAnchor() {
        #expect(PFRuleRenderer.renderAnchor(input(blocking: false)) == "")
    }

    @Test func blockingDeclaresTable() {
        #expect(PFRuleRenderer.renderAnchor(input(blocking: true)).contains("table <drawbridge_blocked> persist"))
    }

    @Test func redirectsDNSAndTLSForBothFamilies() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        #expect(out.contains("port 53 -> 127.0.0.1 port 5353"))
        #expect(out.contains("port 53 -> ::1 port 5353"))
        #expect(out.contains("port 443 -> 127.0.0.1 port 8443"))
        #expect(out.contains("port 443 -> ::1 port 8443"))
    }

    @Test func killsQUIC() {
        #expect(PFRuleRenderer.renderAnchor(input(blocking: true)).contains("block drop out quick proto udp from any to any port 443 user != 555"))
    }

    @Test func blocksAccumulatedTable() {
        #expect(PFRuleRenderer.renderAnchor(input(blocking: true)).contains("block return out quick from any to <drawbridge_blocked> user != 555"))
    }

    // Filter (block) rules carry `user != uid` to spare the daemon's own traffic.
    @Test func blockRulesExcludeDaemonUID() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        for line in out.split(separator: "\n") where line.hasPrefix("block ") {
            #expect(line.contains("user != 555"), "block rule must exclude daemon uid: \(line)")
        }
    }

    // rdr/nat rules must NOT carry a `user` clause — macOS pf rejects it there.
    @Test func rdrRulesHaveNoUserClause() {
        let out = PFRuleRenderer.renderAnchor(input(blocking: true))
        for line in out.split(separator: "\n") where line.hasPrefix("rdr ") {
            #expect(!line.contains("user"), "rdr rule must not contain a user clause: \(line)")
        }
    }
}
