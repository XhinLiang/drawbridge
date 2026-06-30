import Foundation
import Darwin
import DrawbridgeCore

/// Transparent UDP DNS proxy. pf rdr's outbound :53 here. For whitelist names
/// while blocking it answers NXDOMAIN; otherwise it forwards to the system
/// upstream resolvers and relays the reply, feeding learned A/AAAA back.
///
/// NOTE: upstream selection reads the system resolvers (`/etc/resolv.conf`),
/// which macOS keeps in sync with the active interface/VPN. Recovering the
/// per-datagram original upstream via UDP DIOCNATLOOK is a root-only refinement
/// validated by the Plan 3 spike; the policy itself is unit-tested in Core.
final class DNSProxy {
    private let port: UInt16
    private let relayPortLow: UInt16
    private let relayPortHigh: UInt16
    private let stateProvider: () -> (blocking: Bool, matcher: DomainMatcher)
    private let onLearnedIPs: ([IPAddress]) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.dns", attributes: .concurrent)
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    init(port: UInt16,
         relayPortLow: UInt16,
         relayPortHigh: UInt16,
         stateProvider: @escaping () -> (blocking: Bool, matcher: DomainMatcher),
         onLearnedIPs: @escaping ([IPAddress]) -> Void) {
        self.port = port
        self.relayPortLow = relayPortLow
        self.relayPortHigh = relayPortHigh
        self.stateProvider = stateProvider
        self.onLearnedIPs = onLearnedIPs
    }

    func start() {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { close(fd); fd = -1; return }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.handleDatagram() }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); if fd >= 0 { close(fd) } }

    private func handleDatagram() {
        var buf = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_storage()
        var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let n = withUnsafeMutablePointer(to: &from) { fp in
            fp.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, &buf, buf.count, 0, $0, &fromLen)
            }
        }
        guard n > 0, let q = DNSMessage.parseQuestion(Array(buf[0..<n])) else { return }
        let query = Array(buf[0..<n])

        let state = stateProvider()
        switch PolicyEngine.dnsVerdict(blocking: state.blocking, queryName: q.name, matcher: state.matcher) {
        case .nxdomain:
            if let resp = DNSMessage.makeNXDOMAIN(forQuery: query) {
                sendBack(resp, to: &from, len: fromLen)
            }
        case .forward:
            forwardUpstream(query, replyTo: &from, replyLen: fromLen)
        }
    }

    private func forwardUpstream(_ query: [UInt8], replyTo from: inout sockaddr_storage, replyLen: socklen_t) {
        guard let upstream = DNSProxy.systemUpstream() else { return }
        let us = socket(AF_INET, SOCK_DGRAM, 0)
        guard us >= 0 else { return }
        defer { close(us) }
        RelaySocket.bindSourcePort(us, low: relayPortLow, high: relayPortHigh)  // exempt from rdr (ADR 0001)
        var dst = upstream
        _ = withUnsafePointer(to: &dst) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(us, query, query.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(us, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var rbuf = [UInt8](repeating: 0, count: 4096)
        let rn = recv(us, &rbuf, rbuf.count, 0)
        guard rn > 0 else { return }
        let reply = Array(rbuf[0..<rn])
        onLearnedIPs(DNSMessage.extractAddresses(fromResponse: reply))
        sendBack(reply, to: &from, len: replyLen)
    }

    private func sendBack(_ bytes: [UInt8], to addr: inout sockaddr_storage, len: socklen_t) {
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, len)
            }
        }
    }

    /// First IPv4 `nameserver` from /etc/resolv.conf, else 1.1.1.1 as a fallback.
    static func systemUpstream() -> sockaddr_in? {
        var ip = "1.1.1.1"
        if let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("nameserver ") {
                let candidate = line.dropFirst("nameserver ".count).trimmingCharacters(in: .whitespaces)
                if IPAddress(candidate).flatMap({ if case .v4 = $0 { return true } else { return false } }) == true {
                    ip = candidate; break
                }
            }
        }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(53).bigEndian
        guard ip.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else { return nil }
        return addr
    }
}
