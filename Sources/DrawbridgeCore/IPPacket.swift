/// Source-agnostic IP packet parsing for the userspace netstack. The packet
/// bytes come from a utun fd (TUN) or an NE flow — parsing is identical.
/// Bounds-safe: malformed/short input returns nil, never a crash.
public struct IPPacket: Equatable {
    public enum Version: Equatable { case v4, v6 }
    public let version: Version
    public let proto: UInt8          // e.g. 6 = TCP, 17 = UDP
    public let source: IPAddress
    public let destination: IPAddress
    public let payloadRange: Range<Int>   // indices into the original buffer

    /// TCP = 6, UDP = 17 per IANA.
    public static let protoTCP: UInt8 = 6
    public static let protoUDP: UInt8 = 17

    public init?(_ b: [UInt8]) {
        guard let first = b.first else { return nil }
        switch first >> 4 {
        case 4:  self.init(v4: b)
        case 6:  self.init(v6: b)
        default: return nil
        }
        // failable inits set self; if they returned nil we never reach here
    }

    private init?(v4 b: [UInt8]) {
        guard b.count >= 20 else { return nil }
        let ihl = Int(b[0] & 0x0F) * 4
        guard ihl >= 20, b.count >= ihl else { return nil }
        self.version = .v4
        self.proto = b[9]
        self.source = .v4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
        self.destination = .v4(UInt32(b[16]) << 24 | UInt32(b[17]) << 16 | UInt32(b[18]) << 8 | UInt32(b[19]))
        // total length (bytes 2-3) bounds the payload; fall back to buffer end.
        let total = Int(b[2]) << 8 | Int(b[3])
        let end = (total >= ihl && total <= b.count) ? total : b.count
        self.payloadRange = ihl ..< end
    }

    private init?(v6 b: [UInt8]) {
        guard b.count >= 40 else { return nil }
        self.version = .v6
        self.proto = b[6]   // next header (no extension-header walk — sufficient for TCP/UDP first hop)
        self.source = .v6(Array(b[8 ..< 24]))
        self.destination = .v6(Array(b[24 ..< 40]))
        let payloadLen = Int(b[4]) << 8 | Int(b[5])
        let end = (payloadLen > 0 && 40 + payloadLen <= b.count) ? 40 + payloadLen : b.count
        self.payloadRange = 40 ..< end
    }
}
