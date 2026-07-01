/// Source-agnostic UDP datagram parsing for the userspace netstack (the DNS
/// path: DNS arrives as UDP/IP once traffic is routed into the utun/NE flow).
public struct UDPDatagram: Equatable {
    public let sourcePort: UInt16
    public let destPort: UInt16
    public let payloadRange: Range<Int>   // indices into the original buffer

    public init?(_ b: [UInt8], _ range: Range<Int>) {
        let s = range.lowerBound
        guard range.lowerBound >= 0, range.upperBound <= b.count, range.count >= 8 else { return nil }
        self.sourcePort = UInt16(b[s]) << 8 | UInt16(b[s + 1])
        self.destPort = UInt16(b[s + 2]) << 8 | UInt16(b[s + 3])
        let length = Int(b[s + 4]) << 8 | Int(b[s + 5])
        // UDP length includes the 8-byte header; clamp to the available bytes.
        let end = (length >= 8 && s + length <= b.count) ? s + length : range.upperBound
        self.payloadRange = (s + 8) ..< end
    }
}
