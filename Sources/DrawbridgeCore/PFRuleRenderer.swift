/// Inputs needed to render the Drawbridge pf anchor for the current state.
public struct PFRenderInput: Equatable {
    public var blocking: Bool          // true when off-intranet
    public var daemonUID: UInt32       // excluded from filter rules to spare daemon traffic
    public var dnsProxyPort: UInt16
    public var sniProxyPort: UInt16
    public var blockedTableName: String
    /// Reserved source-port range the daemon binds its relay/forward sockets to.
    /// Exempted from rdr (via `no rdr`) so the proxies' own upstream connections
    /// are not re-redirected into themselves. See ADR 0001.
    public var relayPortLow: UInt16
    public var relayPortHigh: UInt16

    public init(blocking: Bool, daemonUID: UInt32, dnsProxyPort: UInt16,
                sniProxyPort: UInt16, blockedTableName: String,
                relayPortLow: UInt16 = 50000, relayPortHigh: UInt16 = 50099) {
        self.blocking = blocking
        self.daemonUID = daemonUID
        self.dnsProxyPort = dnsProxyPort
        self.sniProxyPort = sniProxyPort
        self.blockedTableName = blockedTableName
        self.relayPortLow = relayPortLow
        self.relayPortHigh = relayPortHigh
    }
}

/// Renders the pf anchor ruleset text. Single source of truth for pf syntax.
public enum PFRuleRenderer {
    public static func renderAnchor(_ i: PFRenderInput) -> String {
        guard i.blocking else { return "" }
        let uid = i.daemonUID
        let table = i.blockedTableName
        let r = "\(i.relayPortLow):\(i.relayPortHigh)"
        // NOTE: macOS pf (OpenBSD-4.x grammar) does NOT accept a `user` clause on
        // rdr/nat rules — only on filter rules — and evaluates translation BEFORE
        // filtering, so the daemon's own relay can't be exempted from rdr by uid.
        // Instead the proxies bind their relay/forward sockets to the reserved
        // source-port range R; the `no rdr ... from any port R` rules below (which
        // win by last-match) keep those connections from looping. See ADR 0001.
        let lines: [String] = [
            "table <\(table)> persist",
            // DNS interception (transparent): TCP+UDP 53 → local DNS proxy
            "rdr pass inet proto { tcp udp } from any to any port 53 -> 127.0.0.1 port \(i.dnsProxyPort)",
            "rdr pass inet6 proto { tcp udp } from any to any port 53 -> ::1 port \(i.dnsProxyPort)",
            // TLS interception: TCP 443 → local SNI proxy
            "rdr pass inet proto tcp from any to any port 443 -> 127.0.0.1 port \(i.sniProxyPort)",
            "rdr pass inet6 proto tcp from any to any port 443 -> ::1 port \(i.sniProxyPort)",
            // Loop-prevention: exempt the daemon's own relay/forward sockets
            // (bound to source-port range R) from the rdr rules above.
            "no rdr proto udp from any port \(r) to any port 53",
            "no rdr proto tcp from any port \(r) to any port 53",
            "no rdr proto tcp from any port \(r) to any port 443",
            // Kill QUIC so HTTP/3 falls back to TCP 443 (which we inspect)
            "block drop out quick proto udp from any to any port 443 user != \(uid)",
            "block drop out quick inet6 proto udp from any to any port 443 user != \(uid)",
            // Block non-443 traffic to accumulated whitelist prefixes (fast RST)
            "block return out quick from any to <\(table)> user != \(uid)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}
