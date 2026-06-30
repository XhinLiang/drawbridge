import Foundation
import Darwin
import DrawbridgeCore

/// Maintains the accumulated set of whitelist-derived prefixes: learns IPs from
/// the DNS proxy in real time and periodically re-resolves the whitelist.
final class IPAccumulator {
    private var set = AccumulatedIPSet()
    private let config: DrawbridgeConfig
    private let onTableChanged: ([CIDR]) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.accum")
    private var timer: DispatchSourceTimer?

    init(config: DrawbridgeConfig, onTableChanged: @escaping ([CIDR]) -> Void) {
        self.config = config
        self.onTableChanged = onTableChanged
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .seconds(max(1, config.ipRefreshSeconds)))
        t.setEventHandler { [weak self] in self?.refreshLocked() }
        t.resume()
        timer = t
    }
    func stop() { timer?.cancel() }

    /// Real-time learning from observed DNS answers.
    func learn(_ ips: [IPAddress]) {
        queue.async { [weak self] in
            guard let self else { return }
            var changed = false
            for ip in ips where self.set.add(ip) { changed = true }
            if changed { self.onTableChanged(self.set.sortedCIDRs()) }
        }
    }

    func refreshNow() { queue.async { [weak self] in self?.refreshLocked() } }

    private func refreshLocked() {
        var changed = false
        for name in config.whitelist {
            for ip in IPAccumulator.resolve(name) where set.add(ip) { changed = true }
        }
        if changed { onTableChanged(set.sortedCIDRs()) }
    }

    var currentCIDRs: [CIDR] { queue.sync { set.sortedCIDRs() } }
    func contains(_ ip: IPAddress) -> Bool { queue.sync { set.contains(ip) } }

    static func resolve(_ host: String) -> [IPAddress] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0 else { return [] }
        defer { freeaddrinfo(res) }
        var out: [IPAddress] = []
        var p = res
        while let cur = p {
            if cur.pointee.ai_family == AF_INET {
                cur.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    out.append(.v4(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)))
                }
            } else if cur.pointee.ai_family == AF_INET6 {
                cur.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    out.append(.v6(withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }))
                }
            }
            p = cur.pointee.ai_next
        }
        return out
    }
}
