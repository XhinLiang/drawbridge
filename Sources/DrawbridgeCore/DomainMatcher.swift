/// Case-insensitive, dot-boundary suffix matcher for the domain whitelist.
public struct DomainMatcher {
    private let suffixes: [String]

    public init(whitelist: [String]) {
        self.suffixes = whitelist
            .map { DomainMatcher.normalize($0) }
            .filter { !$0.isEmpty }
    }

    /// True if `host` equals a whitelist entry or is a subdomain of one.
    public func matches(_ host: String) -> Bool {
        let h = DomainMatcher.normalize(host)
        guard !h.isEmpty else { return false }
        for s in suffixes where h == s || h.hasSuffix("." + s) {
            return true
        }
        return false
    }

    /// Lowercase and strip leading/trailing dots. Shared with Config validation.
    static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        while t.hasSuffix(".") { t.removeLast() }
        while t.hasPrefix(".") { t.removeFirst() }
        return t
    }
}
