/// Inputs needed to render the Drawbridge pf anchor for the current state.
public struct PFRenderInput: Equatable {
    public var blocking: Bool          // true when off-intranet
    public var daemonUID: UInt32       // excluded from every rule to avoid relay loops
    public var dnsProxyPort: UInt16
    public var sniProxyPort: UInt16
    public var blockedTableName: String

    public init(blocking: Bool, daemonUID: UInt32, dnsProxyPort: UInt16,
                sniProxyPort: UInt16, blockedTableName: String) {
        self.blocking = blocking
        self.daemonUID = daemonUID
        self.dnsProxyPort = dnsProxyPort
        self.sniProxyPort = sniProxyPort
        self.blockedTableName = blockedTableName
    }
}

/// Renders the pf anchor ruleset text. Single source of truth for pf syntax.
public enum PFRuleRenderer {
    public static func renderAnchor(_ i: PFRenderInput) -> String {
        guard i.blocking else { return "" }
        let uid = i.daemonUID
        let table = i.blockedTableName
        let lines: [String] = [
            "table <\(table)> persist",
            // DNS interception (transparent): TCP+UDP 53 → local DNS proxy.
            // NOTE: macOS pf (OpenBSD-4.x grammar) does NOT accept a `user`
            // clause on rdr/nat rules — only on filter rules — so loop-prevention
            // for the daemon's own forwarded/relayed traffic is handled by the
            // `block`/filter rules below (user != uid) and finalized by the root
            // spike, not by a `user` clause here.
            "rdr pass inet proto { tcp udp } from any to any port 53 -> 127.0.0.1 port \(i.dnsProxyPort)",
            "rdr pass inet6 proto { tcp udp } from any to any port 53 -> ::1 port \(i.dnsProxyPort)",
            // TLS interception: TCP 443 → local SNI proxy
            "rdr pass inet proto tcp from any to any port 443 -> 127.0.0.1 port \(i.sniProxyPort)",
            "rdr pass inet6 proto tcp from any to any port 443 -> ::1 port \(i.sniProxyPort)",
            // Kill QUIC so HTTP/3 falls back to TCP 443 (which we inspect)
            "block drop out quick proto udp from any to any port 443 user != \(uid)",
            "block drop out quick inet6 proto udp from any to any port 443 user != \(uid)",
            // Block non-443 traffic to accumulated whitelist prefixes (fast RST)
            "block return out quick from any to <\(table)> user != \(uid)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}
