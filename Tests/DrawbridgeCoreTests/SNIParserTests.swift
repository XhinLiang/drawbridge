import Testing
@testable import DrawbridgeCore

struct SNIParserTests {
    // --- fixture builders ---
    private func u16(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
    private func u24(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }

    private func serverNameExt(_ host: String) -> [UInt8] {
        let h = Array(host.utf8)
        let entry: [UInt8] = [0x00] + u16(h.count) + h         // host_name type + len + host
        let list = u16(entry.count) + entry
        return u16(0x0000) + u16(list.count) + list            // ext type 0 + len + list
    }
    private func echExt() -> [UInt8] { [0xfe, 0x0d] + u16(4) + [0, 0, 0, 0] }

    private func clientHello(extensions: [UInt8]) -> [UInt8] {
        var body: [UInt8] = []
        body += [0x03, 0x03]                              // client_version
        body += [UInt8](repeating: 0, count: 32)         // random
        body += [0x00]                                   // session_id len
        body += u16(2) + [0x13, 0x01]                    // cipher suites
        body += [0x01, 0x00]                             // compression methods
        body += u16(extensions.count) + extensions
        let hs: [UInt8] = [0x01] + u24(body.count) + body
        return [0x16, 0x03, 0x01] + u16(hs.count) + hs
    }

    // --- tests ---
    @Test func extractsSNI() {
        #expect(SNIParser.parseClientHello(clientHello(extensions: serverNameExt("wiki.corp.com"))) == .sni("wiki.corp.com"))
    }

    @Test func echWithoutSNIIsEncrypted() {
        #expect(SNIParser.parseClientHello(clientHello(extensions: echExt())) == .encrypted)
    }

    @Test func noExtensionsIsNoSNI() {
        #expect(SNIParser.parseClientHello(clientHello(extensions: [])) == .noSNI)
    }

    @Test func nonHandshakeIsNotTLS() {
        #expect(SNIParser.parseClientHello([0x17, 0x03, 0x03, 0x00, 0x05, 1, 2, 3, 4, 5]) == .notTLS)
    }

    @Test func truncatedIsIncomplete() {
        let full = clientHello(extensions: serverNameExt("corp.com"))
        #expect(SNIParser.parseClientHello(Array(full.prefix(8))) == .incomplete)
    }

    @Test func emptyIsIncomplete() {
        #expect(SNIParser.parseClientHello([]) == .incomplete)
    }
}
