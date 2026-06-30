public enum ClientHelloResult: Equatable {
    case sni(String)
    case noSNI
    case encrypted
    case notTLS
    case incomplete
}

/// Extracts the SNI from a TLS ClientHello, or classifies why it can't.
public enum SNIParser {
    private static let handshakeContentType: UInt8 = 0x16
    private static let clientHelloType: UInt8 = 0x01
    private static let extServerName: UInt16 = 0x0000
    private static let extECH: UInt16 = 0xfe0d

    public static func parseClientHello(_ bytes: [UInt8]) -> ClientHelloResult {
        var r = ByteReader(bytes)

        // TLS record header
        guard let contentType = r.u8() else { return .incomplete }
        guard contentType == handshakeContentType else { return .notTLS }
        guard r.skip(2) else { return .incomplete }                 // record version
        guard let recordLen = r.u16() else { return .incomplete }
        guard r.remaining >= Int(recordLen) else { return .incomplete }

        // Handshake header
        guard let hsType = r.u8() else { return .incomplete }
        guard hsType == clientHelloType else { return .notTLS }
        guard r.skip(3) else { return .incomplete }                 // handshake length

        // ClientHello body up to extensions
        guard r.skip(2) else { return .incomplete }                 // client_version
        guard r.skip(32) else { return .incomplete }                // random
        guard let sidLen = r.u8(), r.skip(Int(sidLen)) else { return .incomplete }
        guard let csLen = r.u16(), r.skip(Int(csLen)) else { return .incomplete }
        guard let compLen = r.u8(), r.skip(Int(compLen)) else { return .incomplete }

        // Extensions
        guard let extTotal = r.u16() else { return .noSNI }          // no extensions block
        guard r.remaining >= Int(extTotal) else { return .incomplete }

        var echPresent = false
        var bytesLeft = Int(extTotal)
        while bytesLeft >= 4 {
            guard let extType = r.u16(), let extLen = r.u16() else { return .incomplete }
            bytesLeft -= 4
            guard bytesLeft >= Int(extLen), let extData = r.take(Int(extLen)) else { return .incomplete }
            bytesLeft -= Int(extLen)

            if extType == extServerName {
                if let name = parseServerName(extData) { return .sni(name) }
            } else if extType == extECH {
                echPresent = true
            }
        }
        return echPresent ? .encrypted : .noSNI
    }

    private static func parseServerName(_ data: [UInt8]) -> String? {
        var r = ByteReader(data)
        guard let listLen = r.u16(), r.remaining >= Int(listLen) else { return nil }
        while r.remaining >= 3 {
            guard let nameType = r.u8(), let nameLen = r.u16(), let host = r.take(Int(nameLen)) else { return nil }
            if nameType == 0 { return String(decoding: host, as: UTF8.self) }
        }
        return nil
    }
}

/// Bounds-safe forward byte cursor shared by the wire parsers.
struct ByteReader {
    private let bytes: [UInt8]
    private var idx = 0
    init(_ b: [UInt8]) { bytes = b }

    var remaining: Int { bytes.count - idx }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { idx += 1 }
        return bytes[idx]
    }
    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { idx += 2 }
        return UInt16(bytes[idx]) << 8 | UInt16(bytes[idx + 1])
    }
    mutating func skip(_ n: Int) -> Bool {
        guard n >= 0, remaining >= n else { return false }
        idx += n
        return true
    }
    mutating func take(_ n: Int) -> [UInt8]? {
        guard n >= 0, remaining >= n else { return nil }
        defer { idx += n }
        return Array(bytes[idx ..< idx + n])
    }
}
