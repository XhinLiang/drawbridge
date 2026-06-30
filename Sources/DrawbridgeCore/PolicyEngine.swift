public enum DNSVerdict: Equatable { case nxdomain, forward }
public enum TLSVerdict: Equatable { case drop, relay }

/// The single place where parsed inputs + intranet state become an action.
public enum PolicyEngine {
    public static func dnsVerdict(blocking: Bool, queryName: String, matcher: DomainMatcher) -> DNSVerdict {
        guard blocking else { return .forward }
        return matcher.matches(queryName) ? .nxdomain : .forward
    }

    public static func tlsVerdict(blocking: Bool,
                                  hello: ClientHelloResult,
                                  matcher: DomainMatcher,
                                  dstInBlockedSet: Bool) -> TLSVerdict {
        guard blocking else { return .relay }
        switch hello {
        case .sni(let host):
            return matcher.matches(host) ? .drop : .relay
        case .encrypted:
            return .drop                                  // strict ECH posture
        case .incomplete:
            return .drop                                  // fail-closed when undecidable
        case .noSNI, .notTLS:
            return dstInBlockedSet ? .drop : .relay       // fall back to IP knowledge
        }
    }
}
