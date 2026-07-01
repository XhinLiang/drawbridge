/// Source-agnostic TCP segment parsing for the userspace netstack.
/// Parses the TCP header out of an IP packet's payload range (bounds-safe).
public struct TCPSegment: Equatable {
    public let sourcePort: UInt16
    public let destPort: UInt16
    public let seq: UInt32
    public let ack: UInt32
    public let flags: UInt8            // FIN=0x01 SYN=0x02 RST=0x04 PSH=0x08 ACK=0x10
    public let payloadRange: Range<Int> // indices into the original buffer

    public var isSYN: Bool { flags & 0x02 != 0 }
    public var isACK: Bool { flags & 0x10 != 0 }
    public var isFIN: Bool { flags & 0x01 != 0 }
    public var isRST: Bool { flags & 0x04 != 0 }

    /// Parse the TCP segment occupying `range` within `b`.
    public init?(_ b: [UInt8], _ range: Range<Int>) {
        let s = range.lowerBound
        guard range.lowerBound >= 0, range.upperBound <= b.count, range.count >= 20 else { return nil }
        let dataOffset = Int(b[s + 12] >> 4) * 4
        guard dataOffset >= 20, range.count >= dataOffset else { return nil }
        self.sourcePort = UInt16(b[s]) << 8 | UInt16(b[s + 1])
        self.destPort = UInt16(b[s + 2]) << 8 | UInt16(b[s + 3])
        self.seq = UInt32(b[s + 4]) << 24 | UInt32(b[s + 5]) << 16 | UInt32(b[s + 6]) << 8 | UInt32(b[s + 7])
        self.ack = UInt32(b[s + 8]) << 24 | UInt32(b[s + 9]) << 16 | UInt32(b[s + 10]) << 8 | UInt32(b[s + 11])
        self.flags = b[s + 13]
        self.payloadRange = (s + dataOffset) ..< range.upperBound
    }
}
