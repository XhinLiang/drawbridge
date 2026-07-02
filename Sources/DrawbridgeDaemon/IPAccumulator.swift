import Foundation
import Darwin
import DrawbridgeCore

/// Maintains the accumulated set of whitelist-derived prefixes: learns IPs from
/// the DNS proxy in real time and periodically re-resolves the whitelist.
final class IPAccumulator {
    private var set = AccumulatedIPSet()
    private var config: DrawbridgeConfig
    private let resolver: (String) -> [IPAddress]
    private let onTableChanged: ([CIDR]) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.accum")
    private var timer: DispatchSourceTimer?

    init(config: DrawbridgeConfig,
         resolver: @escaping (String) -> [IPAddress] = IPAccumulator.resolve,
         onTableChanged: @escaping ([CIDR]) -> Void) {
        self.config = config
        self.resolver = resolver
        self.onTableChanged = onTableChanged
    }

    func start() {
        daemonLog("ip-accumulator start whitelist=\(config.whitelist)")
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

    func updateConfig(_ newConfig: DrawbridgeConfig) {
        queue.sync {
            daemonLog("ip-accumulator update whitelist=\(newConfig.whitelist)")
            config = newConfig
            set = AccumulatedIPSet()
            refreshLocked()
        }
    }

    private func refreshLocked() {
        var changed = false
        for entry in config.whitelist {
            if let cidr = CIDR(entry) {
                if set.add(cidr) {
                    daemonLog("ip-accumulator static \(entry) -> \(cidr.description)")
                    changed = true
                }
                continue
            }
            let ips = resolver(entry)
            daemonLog("ip-accumulator resolved \(entry) -> \(ips.map { $0.presentation })")
            for ip in ips where set.add(ip) { changed = true }
        }
        let cidrs = set.sortedCIDRs()
        daemonLog("ip-accumulator cidrs=\(cidrs.map { $0.description }) changed=\(changed)")
        if changed { onTableChanged(cidrs) }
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
