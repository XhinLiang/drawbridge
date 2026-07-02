import Foundation

/// One intranet-probe target. `host` is an IP literal (never a hostname).
public struct ProbeEndpoint: Codable, Equatable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// The full, user-editable Drawbridge configuration.
public struct DrawbridgeConfig: Codable, Equatable {
    public var whitelist: [String]
    public var probeEndpoints: [ProbeEndpoint]
    public var probeIntervalSeconds: Int
    public var probeTimeoutMillis: Int
    public var successThreshold: Int
    public var ipRefreshSeconds: Int

    public init(
        whitelist: [String] = [],
        probeEndpoints: [ProbeEndpoint] = [],
        probeIntervalSeconds: Int = 7,
        probeTimeoutMillis: Int = 1000,
        successThreshold: Int = 2,
        ipRefreshSeconds: Int = 600
    ) {
        self.whitelist = whitelist
        self.probeEndpoints = probeEndpoints
        self.probeIntervalSeconds = probeIntervalSeconds
        self.probeTimeoutMillis = probeTimeoutMillis
        self.successThreshold = successThreshold
        self.ipRefreshSeconds = ipRefreshSeconds
    }
}

public enum ConfigValidationError: Equatable, CustomStringConvertible {
    case invalidDomain(String)
    case invalidProbeHost(String)
    case invalidProbePort(String)
    case noProbeEndpoints
    case invalidSetting(String)

    public var description: String {
        switch self {
        case .invalidDomain(let d):   return "invalid block entry (need domain or IP/CIDR): \(d)"
        case .invalidProbeHost(let h): return "probe host is not an IP literal: \(h)"
        case .invalidProbePort(let e): return "probe port must be 1-65535: \(e)"
        case .noProbeEndpoints:        return "at least one probe endpoint is required"
        case .invalidSetting(let s):   return "setting must be >= 1: \(s)"
        }
    }
}

public extension DrawbridgeConfig {
    /// Block-list entries that are static IP prefixes (bare IP or CIDR).
    /// The JSON key stays `whitelist` for compatibility with deployed configs.
    var staticCIDRs: [CIDR] { whitelist.compactMap { CIDR($0) } }

    /// Block-list entries treated as domain suffixes.
    var domainEntries: [String] { whitelist.filter { CIDR($0) == nil } }

    /// Returns all validation problems (empty array = valid).
    func validate() -> [ConfigValidationError] {
        var errors: [ConfigValidationError] = []

        for entry in whitelist
        where !DrawbridgeConfig.isValidDomain(entry) && CIDR(entry) == nil {
            errors.append(.invalidDomain(entry))
        }

        if probeEndpoints.isEmpty {
            errors.append(.noProbeEndpoints)
        }
        for ep in probeEndpoints {
            if IPAddress(ep.host) == nil {
                errors.append(.invalidProbeHost(ep.host))
            }
            if ep.port == 0 {
                errors.append(.invalidProbePort("\(ep.host):\(ep.port)"))
            }
        }

        if probeIntervalSeconds < 1 { errors.append(.invalidSetting("probeIntervalSeconds")) }
        if probeTimeoutMillis < 1   { errors.append(.invalidSetting("probeTimeoutMillis")) }
        if successThreshold < 1     { errors.append(.invalidSetting("successThreshold")) }
        if ipRefreshSeconds < 1     { errors.append(.invalidSetting("ipRefreshSeconds")) }

        return errors
    }

    /// A pragmatic hostname check: >= 2 dot-separated labels, each 1-63 chars
    /// of ASCII letters/digits/hyphen, hyphen not leading/trailing.
    static func isValidDomain(_ s: String) -> Bool {
        let host = DomainMatcher.normalize(s)
        guard !host.isEmpty, host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.count) else { return false }
            guard label.first != "-", label.last != "-" else { return false }
            for ch in label {
                guard ch.isASCII, ch.isLetter || ch.isNumber || ch == "-" else { return false }
            }
        }
        return true
    }
}
