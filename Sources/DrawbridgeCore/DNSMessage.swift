public enum DNSMessage {
    /// Parse the (single) question's name and qtype. Returns nil if malformed.
    public static func parseQuestion(_ bytes: [UInt8]) -> (name: String, qtype: UInt16)? {
        guard bytes.count >= 12 else { return nil }
        guard let (labels, after) = readName(bytes, 12, allowPointer: false) else { return nil }
        guard after + 4 <= bytes.count else { return nil }
        let qtype = UInt16(bytes[after]) << 8 | UInt16(bytes[after + 1])
        return (labels.joined(separator: "."), qtype)
    }

    /// Build an NXDOMAIN response echoing the query's ID and question.
    public static func makeNXDOMAIN(forQuery q: [UInt8]) -> [UInt8]? {
        guard q.count >= 12 else { return nil }
        guard let (_, afterName) = readName(q, 12, allowPointer: false) else { return nil }
        let questionEnd = afterName + 4   // qtype + qclass
        guard questionEnd <= q.count else { return nil }

        var resp = Array(q[0 ..< questionEnd])
        let rd = q[2] & 0x01
        let opcode = q[2] & 0x78
        resp[2] = 0x80 | opcode | rd      // QR=1, copy opcode+RD
        resp[3] = 0x03                    // RA=0, RCODE=NXDOMAIN
        resp[4] = 0x00; resp[5] = 0x01    // QDCOUNT=1
        resp[6] = 0x00; resp[7] = 0x00    // ANCOUNT=0
        resp[8] = 0x00; resp[9] = 0x00    // NSCOUNT=0
        resp[10] = 0x00; resp[11] = 0x00  // ARCOUNT=0
        return resp
    }

    /// Extract A (type 1) and AAAA (type 28) addresses from a response.
    public static func extractAddresses(fromResponse bytes: [UInt8]) -> [IPAddress] {
        guard bytes.count >= 12 else { return [] }
        let qd = Int(bytes[4]) << 8 | Int(bytes[5])
        let an = Int(bytes[6]) << 8 | Int(bytes[7])
        var idx = 12

        for _ in 0 ..< qd {
            guard let after = skipName(bytes, idx) else { return [] }
            idx = after + 4
        }

        var out: [IPAddress] = []
        for _ in 0 ..< an {
            guard let afterName = skipName(bytes, idx), afterName + 10 <= bytes.count else { break }
            let type = Int(bytes[afterName]) << 8 | Int(bytes[afterName + 1])
            let rdlen = Int(bytes[afterName + 8]) << 8 | Int(bytes[afterName + 9])
            let rd = afterName + 10
            guard rd + rdlen <= bytes.count else { break }
            if type == 1, rdlen == 4 {
                let v = UInt32(bytes[rd]) << 24 | UInt32(bytes[rd + 1]) << 16
                      | UInt32(bytes[rd + 2]) << 8 | UInt32(bytes[rd + 3])
                out.append(.v4(v))
            } else if type == 28, rdlen == 16 {
                out.append(.v6(Array(bytes[rd ..< rd + 16])))
            }
            idx = rd + rdlen
        }
        return out
    }

    // MARK: - name helpers

    /// Read uncompressed labels (question section). Returns labels + index after the null byte.
    private static func readName(_ bytes: [UInt8], _ start: Int, allowPointer: Bool) -> ([String], Int)? {
        var idx = start
        var labels: [String] = []
        while idx < bytes.count {
            let len = Int(bytes[idx])
            if len == 0 { return (labels, idx + 1) }
            if len & 0xC0 != 0 { return allowPointer ? (labels, idx + 2) : nil }
            guard idx + 1 + len <= bytes.count else { return nil }
            labels.append(String(decoding: bytes[idx + 1 ..< idx + 1 + len], as: UTF8.self))
            idx += 1 + len
        }
        return nil
    }

    /// Skip a name (compression-aware). Returns the index just past the name.
    private static func skipName(_ bytes: [UInt8], _ start: Int) -> Int? {
        var idx = start
        while idx < bytes.count {
            let len = Int(bytes[idx])
            if len == 0 { return idx + 1 }
            if len & 0xC0 == 0xC0 { return idx + 2 }   // pointer terminates the name
            idx += 1 + len
            if idx > bytes.count { return nil }
        }
        return nil
    }
}

public extension IPAddress {
    /// 16 raw bytes (v6 as-is, v4 left-padded — used for wire encoding/tests).
    var packed: [UInt8] {
        switch self {
        case .v6(let b): return b
        case .v4(let h): return [UInt8(truncatingIfNeeded: h >> 24),
                                 UInt8(truncatingIfNeeded: h >> 16),
                                 UInt8(truncatingIfNeeded: h >> 8),
                                 UInt8(truncatingIfNeeded: h)]
        }
    }
}
