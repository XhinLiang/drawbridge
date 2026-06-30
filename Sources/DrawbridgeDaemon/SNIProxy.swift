import Foundation
import Darwin
import DrawbridgeCore

/// Transparent TLS proxy. pf rdr's outbound :443 here. It recovers the original
/// destination (DIOCNATLOOK), peeks the ClientHello, and either drops fast
/// (SNI match / ECH / undecidable) or relays to the original server.
final class SNIProxy {
    private let port: UInt16
    private let pfFD: Int32
    private let relayPortLow: UInt16
    private let relayPortHigh: UInt16
    private let stateProvider: () -> (blocking: Bool, matcher: DomainMatcher)
    private let isBlockedIP: (IPAddress) -> Bool
    private let onBlocked: (String) -> Void
    /// Original-destination resolver. Defaults to the pf `DIOCNATLOOK` path;
    /// injectable so the drop/relay decision can be tested without root.
    private let resolveOriginalDst: (Int32, sockaddr_storage) -> (IPAddress, UInt16)?
    private let queue = DispatchQueue(label: "io.drawbridge.sni", attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let helloCap = 8192

    init(port: UInt16, pfFD: Int32,
         relayPortLow: UInt16,
         relayPortHigh: UInt16,
         stateProvider: @escaping () -> (blocking: Bool, matcher: DomainMatcher),
         isBlockedIP: @escaping (IPAddress) -> Bool,
         onBlocked: @escaping (String) -> Void,
         resolveOriginalDst: ((Int32, sockaddr_storage) -> (IPAddress, UInt16)?)? = nil) {
        self.port = port
        self.pfFD = pfFD
        self.relayPortLow = relayPortLow
        self.relayPortHigh = relayPortHigh
        self.stateProvider = stateProvider
        self.isBlockedIP = isBlockedIP
        self.onBlocked = onBlocked
        self.resolveOriginalDst = resolveOriginalDst ?? { fd, peer in
            SNIProxy.pfRecoverOriginalDst(cfd: fd, peer: peer, pfFD: pfFD)
        }
    }

    func start() {
        listenFD = socket(AF_INET, SOCK_STREAM, 0)
        guard listenFD >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(listenFD, 128) == 0 else { close(listenFD); listenFD = -1; return }
        let s = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        s.setEventHandler { [weak self] in self?.acceptLoop() }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); if listenFD >= 0 { close(listenFD) } }

    private func acceptLoop() {
        var peer = sockaddr_storage()
        var plen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let cfd = withUnsafeMutablePointer(to: &peer) { pp in
            pp.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listenFD, $0, &plen) }
        }
        guard cfd >= 0 else { return }
        let capturedPeer = peer
        queue.async { [weak self] in self?.handle(cfd, peer: capturedPeer) }
    }

    private func handle(_ cfd: Int32, peer: sockaddr_storage) {
        guard let (origIP, origPort) = resolveOriginalDst(cfd, peer) else { close(cfd); return }

        // Read ClientHello up to cap, classify.
        var hello = [UInt8]()
        var tmp = [UInt8](repeating: 0, count: 4096)
        var result: ClientHelloResult = .incomplete
        while hello.count < helloCap {
            let n = recv(cfd, &tmp, tmp.count, 0)
            if n <= 0 { break }
            hello.append(contentsOf: tmp[0..<n])
            result = SNIParser.parseClientHello(hello)
            if result != .incomplete { break }
        }

        let st = stateProvider()
        let verdict = PolicyEngine.tlsVerdict(blocking: st.blocking, hello: result,
                                              matcher: st.matcher, dstInBlockedSet: isBlockedIP(origIP))
        if verdict == .drop {
            onBlocked(describe(result, ip: origIP))
            close(cfd)
            return
        }

        guard let upstream = connectTCP(to: origIP, port: origPort) else { close(cfd); return }
        _ = hello.withUnsafeBytes { send(upstream, $0.baseAddress, hello.count, 0) }
        pump(cfd, upstream)
    }

    private func describe(_ r: ClientHelloResult, ip: IPAddress) -> String {
        switch r {
        case .sni(let h): return "SNI \(h)"
        case .encrypted:  return "ECH \(ip.presentation)"
        case .incomplete: return "incomplete-hello \(ip.presentation)"
        case .noSNI:      return "no-SNI \(ip.presentation)"
        case .notTLS:     return "non-TLS \(ip.presentation)"
        }
    }

    static func pfRecoverOriginalDst(cfd: Int32, peer: sockaddr_storage, pfFD: Int32) -> (IPAddress, UInt16)? {
        guard pfFD >= 0 else { return nil }
        var local = sockaddr_storage()
        var llen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let rc = withUnsafeMutablePointer(to: &local) { lp in
            lp.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(cfd, $0, &llen) }
        }
        guard rc == 0 else { return nil }
        var peerCopy = peer
        guard let (srcA, srcP) = SNIProxy.v4Parts(&peerCopy),
              let (dstA, dstP) = SNIProxy.v4Parts(&local) else { return nil }
        return OriginalDst.lookupV4(pfFD: pfFD,
                                    srcAddr: UInt32BE(value: srcA), srcPort: UInt16BE(value: srcP),
                                    dstAddr: UInt32BE(value: dstA), dstPort: UInt16BE(value: dstP))
    }

    private static func v4Parts(_ ss: inout sockaddr_storage) -> (UInt32, UInt16)? {
        guard Int32(ss.ss_family) == AF_INET else { return nil }
        return withUnsafePointer(to: &ss) { p in
            p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                ($0.pointee.sin_addr.s_addr, $0.pointee.sin_port)
            }
        }
    }

    private func connectTCP(to ip: IPAddress, port: UInt16) -> Int32? {
        guard case .v4(let h) = ip else { return nil }   // v6 relay added with v6 DIOCNATLOOK
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        RelaySocket.bindSourcePort(fd, low: relayPortLow, high: relayPortHigh)  // exempt from rdr (ADR 0001)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = in_addr_t(h).bigEndian
        let rc = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 { close(fd); return nil }
        return fd
    }

    private func pump(_ a: Int32, _ b: Int32) {
        let g = DispatchGroup()
        for (src, dst) in [(a, b), (b, a)] {
            queue.async(group: g) {
                var buf = [UInt8](repeating: 0, count: 16384)
                while true {
                    let n = recv(src, &buf, buf.count, 0)
                    if n <= 0 { break }
                    var off = 0
                    while off < n {
                        let w = buf.withUnsafeBytes { raw in
                            send(dst, raw.baseAddress!.advanced(by: off), n - off, 0)
                        }
                        if w <= 0 { break }
                        off += w
                    }
                }
                shutdown(dst, SHUT_WR)
            }
        }
        g.notify(queue: queue) { close(a); close(b) }
    }
}
