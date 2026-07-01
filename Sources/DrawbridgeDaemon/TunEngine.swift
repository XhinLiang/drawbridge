import Foundation
import Darwin
import DrawbridgeCore

/// Minimal drop-only TUN engine. Reads IP packets routed into the utun and, for
/// TCP SYNs, writes back a RST (fast-fail) — no relay, no userspace TCP stack,
/// because off-intranet we only ever DROP whitelist traffic. DNS whitelist
/// queries (if :53 is routed in) get NXDOMAIN via the packet-layer netstack.
final class TunEngine {
    private let tun: TunDevice
    private let stateProvider: () -> (blocking: Bool, matcher: DomainMatcher)
    private let onBlocked: (String) -> Void
    private let queue = DispatchQueue(label: "io.drawbridge.tun")
    private var source: DispatchSourceRead?

    init(tun: TunDevice,
         stateProvider: @escaping () -> (blocking: Bool, matcher: DomainMatcher),
         onBlocked: @escaping (String) -> Void = { _ in }) {
        self.tun = tun
        self.stateProvider = stateProvider
        self.onBlocked = onBlocked
    }

    func start() {
        let s = DispatchSource.makeReadSource(fileDescriptor: tun.fd, queue: queue)
        s.setEventHandler { [weak self] in self?.pump() }
        s.resume()
        source = s
    }

    func stop() { source?.cancel() }

    private func pump() {
        for _ in 0..<128 {
            guard let pkt = tun.readPacket() else { break }
            respond(to: pkt)
        }
    }

    /// Pure decision: given an inbound packet + state, what should be written back
    /// into the utun? nil = drop silently. Unit-testable without a real utun.
    static func response(to pkt: [UInt8], blocking: Bool, matcher: DomainMatcher) -> [UInt8]? {
        // DNS whitelist query → NXDOMAIN (only if :53 is routed into the utun).
        if let nx = Netstack.dnsBlockResponseV4(packet: pkt, blocking: blocking, matcher: matcher) {
            return nx
        }
        // TCP SYN to a routed (whitelist) prefix → RST, fast-fail.
        guard blocking,
              let ip = IPPacket(pkt), ip.proto == IPPacket.protoTCP,
              let tcp = TCPSegment(pkt, ip.payloadRange), tcp.isSYN, !tcp.isACK else { return nil }
        return Netstack.rstResponseV4(to: ip, tcp)
    }

    private func respond(to pkt: [UInt8]) {
        let st = stateProvider()
        if let reply = TunEngine.response(to: pkt, blocking: st.blocking, matcher: st.matcher) {
            tun.writePacket(reply)
            if let ip = IPPacket(pkt) { onBlocked("RST \(ip.destination.presentation)") }
        }
        // else: drop silently (no forward path → connection cannot proceed)
    }
}
