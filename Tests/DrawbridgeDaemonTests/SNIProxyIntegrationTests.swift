import Testing
import Foundation
import Darwin
@testable import DrawbridgeDaemon
import DrawbridgeCore

/// End-to-end functional test of the live SNI interception DROP decision — no
/// pf/root. The original-destination lookup is injected; a real TCP client
/// sends a real ClientHello and we verify the proxy drops it and reports it.
struct SNIProxyIntegrationTests {

    private func u16(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
    private func u24(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
    private func serverNameExt(_ host: String) -> [UInt8] {
        let h = Array(host.utf8)
        let entry: [UInt8] = [0x00] + u16(h.count) + h
        let list = u16(entry.count) + entry
        return u16(0x0000) + u16(list.count) + list
    }
    private func clientHello(sni: String) -> [UInt8] {
        var body: [UInt8] = [0x03, 0x03] + [UInt8](repeating: 0, count: 32) + [0x00]
        body += u16(2) + [0x13, 0x01] + [0x01, 0x00]
        let ext = serverNameExt(sni)
        body += u16(ext.count) + ext
        let hs: [UInt8] = [0x01] + u24(body.count) + body
        return [0x16, 0x03, 0x01] + u16(hs.count) + hs
    }

    private func connectAndSend(_ bytes: [UInt8], port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &a.sin_addr) }
        let rc = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { close(fd); return nil }
        _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress, bytes.count, 0) }
        return fd
    }

    @Test func blockingDropsWhitelistSNI() throws {
        let port: UInt16 = 0xDB02   // 56066
        let blockedSem = DispatchSemaphore(value: 0)
        final class Box { var desc = ""; let lock = NSLock() }
        let box = Box()

        let proxy = SNIProxy(
            port: port, pfFD: -1, relayPortLow: 50000, relayPortHigh: 50099,
            stateProvider: { (true, DomainMatcher(whitelist: ["corp.com"])) },
            isBlockedIP: { _ in false },
            onBlocked: { d in box.lock.lock(); box.desc = d; box.lock.unlock(); blockedSem.signal() },
            resolveOriginalDst: { _, _ in (IPAddress("93.184.216.34")!, 443) }  // injected, no pf
        )
        proxy.start()
        defer { proxy.stop() }

        var client: Int32?
        for attempt in 0..<3 {
            client = connectAndSend(clientHello(sni: "wiki.corp.com"), port: port)
            if client != nil || attempt == 2 { break }
        }
        let c = try #require(client, "could not connect to SNI proxy")
        defer { close(c) }

        // The proxy must report the block within the timeout.
        #expect(blockedSem.wait(timeout: .now() + 2) == .success)
        box.lock.lock(); let desc = box.desc; box.lock.unlock()
        #expect(desc == "SNI wiki.corp.com")    // dropped because SNI matched whitelist
    }
}
