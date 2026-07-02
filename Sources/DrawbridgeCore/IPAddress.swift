import Darwin

/// A parsed IPv4 or IPv6 address.
public enum IPAddress: Hashable {
    case v4(UInt32)     // host byte order
    case v6([UInt8])    // 16 bytes, network order

    /// Parse a textual IPv4 or IPv6 address. Returns nil if neither parses.
    public init?(_ string: String) {
        var a4 = in_addr()
        if string.withCString({ inet_pton(AF_INET, $0, &a4) }) == 1 {
            self = .v4(UInt32(bigEndian: a4.s_addr))
            return
        }
        var a6 = in6_addr()
        if string.withCString({ inet_pton(AF_INET6, $0, &a6) }) == 1 {
            let bytes = withUnsafeBytes(of: &a6) { Array($0) }
            self = .v6(bytes)
            return
        }
        return nil
    }

    /// Canonical text form (uses the platform `inet_ntop`).
    public var presentation: String {
        switch self {
        case .v4(let host):
            var addr = in_addr(s_addr: in_addr_t(host).bigEndian)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
            return String(cString: buf)
        case .v6(let bytes):
            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { $0.copyBytes(from: bytes) }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN))
            return String(cString: buf)
        }
    }

    /// The covering prefix used for blocking: /24 for v4, /64 for v6.
    public func cidr() -> CIDR {
        switch self {
        case .v4(let host):
            return CIDR(address: .v4(host & 0xFFFF_FF00), prefixLength: 24)
        case .v6(var bytes):
            for i in 8..<16 { bytes[i] = 0 }
            return CIDR(address: .v6(bytes), prefixLength: 64)
        }
    }
}

/// A network prefix (the unit Drawbridge blocks at).
public struct CIDR: Hashable, CustomStringConvertible {
    public let address: IPAddress
    public let prefixLength: Int

    public init(address: IPAddress, prefixLength: Int) {
        self.address = address
        self.prefixLength = prefixLength
    }

    /// Parse "a.b.c.d/len", "v6::/len", or a bare IP (host prefix: /32, /128).
    /// Host bits beyond the prefix are masked off so routes are well-formed.
    public init?(_ string: String) {
        let parts = string.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, let address = IPAddress(String(first)) else { return nil }
        switch (parts.count, address) {
        case (1, .v4):
            self.init(address: address, prefixLength: 32)
        case (1, .v6):
            self.init(address: address, prefixLength: 128)
        case (2, .v4(let host)):
            guard let len = Int(parts[1]), (0...32).contains(len) else { return nil }
            let mask: UInt32 = len == 0 ? 0 : ~UInt32(0) << (32 - len)
            self.init(address: .v4(host & mask), prefixLength: len)
        case (2, .v6(var bytes)):
            guard let len = Int(parts[1]), (0...128).contains(len) else { return nil }
            for bit in len..<128 { bytes[bit / 8] &= ~(1 << (7 - bit % 8)) }
            self.init(address: .v6(bytes), prefixLength: len)
        default:
            return nil
        }
    }

    public var description: String { "\(address.presentation)/\(prefixLength)" }
}

/// The growing set of whitelist-derived prefixes the daemon will block.
public struct AccumulatedIPSet: Equatable {
    private var cidrs: Set<CIDR> = []

    public init() {}

    /// Insert an IP's covering prefix. Returns true if it was newly added.
    @discardableResult
    public mutating func add(_ ip: IPAddress) -> Bool {
        cidrs.insert(ip.cidr()).inserted
    }

    /// Insert an explicit user-entered prefix. Returns true if newly added.
    @discardableResult
    public mutating func add(_ cidr: CIDR) -> Bool {
        cidrs.insert(cidr).inserted
    }

    /// True if `ip`'s covering prefix is in the set.
    public func contains(_ ip: IPAddress) -> Bool {
        cidrs.contains(ip.cidr())
    }

    /// Deterministically ordered prefixes (for stable pf-table rendering).
    public func sortedCIDRs() -> [CIDR] {
        cidrs.sorted { $0.description < $1.description }
    }
}
