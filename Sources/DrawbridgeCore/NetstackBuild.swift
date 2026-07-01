/// Source-agnostic packet construction for the userspace netstack: Internet
/// checksums and IPv4/TCP builders used to execute verdicts (RST = drop a
/// connection, SYN-ACK = accept it). Pure and unit-testable; the packets are
/// written back to whatever egress the entry provides (utun fd or NE flow).
public enum Netstack {

    /// One's-complement 16-bit Internet checksum over `bytes` (odd length padded).
    public static func internetChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count { sum += UInt32(bytes[i]) << 8 }   // pad last byte
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return UInt16(~sum & 0xFFFF)
    }

    /// Build an IPv4 packet carrying a TCP segment, with correct IP and TCP
    /// checksums. Addresses are host-order UInt32 (as in IPAddress.v4).
    public static func buildIPv4TCP(src: UInt32, dst: UInt32,
                                    srcPort: UInt16, dstPort: UInt16,
                                    seq: UInt32, ack: UInt32,
                                    flags: UInt8, payload: [UInt8] = []) -> [UInt8] {
        let srcB = beBytes(src), dstB = beBytes(dst)

        var tcp: [UInt8] = []
        tcp += [UInt8(srcPort >> 8), UInt8(srcPort & 0xff)]
        tcp += [UInt8(dstPort >> 8), UInt8(dstPort & 0xff)]
        tcp += beBytes(seq)
        tcp += beBytes(ack)
        tcp += [0x50, flags]                     // data offset 5*4=20, flags
        tcp += [0xFF, 0xFF]                       // window
        tcp += [0x00, 0x00]                       // checksum (filled below)
        tcp += [0x00, 0x00]                       // urgent pointer
        tcp += payload

        // TCP checksum over pseudo-header + segment.
        var pseudo = srcB + dstB + [0x00, 0x06]
        pseudo += [UInt8(tcp.count >> 8), UInt8(tcp.count & 0xff)]
        let tcpCk = internetChecksum(pseudo + tcp)
        tcp[16] = UInt8(tcpCk >> 8); tcp[17] = UInt8(tcpCk & 0xff)

        let total = 20 + tcp.count
        var ip: [UInt8] = [0x45, 0x00, UInt8(total >> 8), UInt8(total & 0xff),
                           0x00, 0x00, 0x40, 0x00, 0x40, 0x06, 0x00, 0x00]
        ip += srcB + dstB
        let ipCk = internetChecksum(ip)
        ip[10] = UInt8(ipCk >> 8); ip[11] = UInt8(ipCk & 0xff)

        return ip + tcp
    }

    /// Build the RST(+ACK) that rejects an incoming IPv4 TCP SYN (the "drop").
    public static func rstResponseV4(to ip: IPPacket, _ tcp: TCPSegment) -> [UInt8]? {
        guard ip.version == .v4, case .v4(let s) = ip.source, case .v4(let d) = ip.destination else { return nil }
        // Reply dst→src (swap), RST+ACK, ack = incoming seq + 1 (SYN consumes one seq).
        return buildIPv4TCP(src: d, dst: s, srcPort: tcp.destPort, dstPort: tcp.sourcePort,
                            seq: 0, ack: tcp.seq &+ 1, flags: 0x14 /* RST|ACK */)
    }

    /// Build the SYN-ACK that accepts an incoming IPv4 TCP SYN (the "relay" begin).
    public static func synAckResponseV4(to ip: IPPacket, _ tcp: TCPSegment, seq: UInt32) -> [UInt8]? {
        guard ip.version == .v4, case .v4(let s) = ip.source, case .v4(let d) = ip.destination else { return nil }
        return buildIPv4TCP(src: d, dst: s, srcPort: tcp.destPort, dstPort: tcp.sourcePort,
                            seq: seq, ack: tcp.seq &+ 1, flags: 0x12 /* SYN|ACK */)
    }

    private static func beBytes(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
    }
}
