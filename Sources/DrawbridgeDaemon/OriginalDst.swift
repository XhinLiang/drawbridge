import CPFShim
import DrawbridgeCore
import Darwin

/// Thin newtypes to make "this is already network byte order" explicit at call sites.
struct UInt32BE { let value: UInt32 }
struct UInt16BE { let value: UInt16 }

enum OriginalDst {
    /// Look up the pre-rdr destination for an accepted, redirected IPv4 TCP connection.
    static func lookupV4(pfFD: Int32, srcAddr: UInt32BE, srcPort: UInt16BE,
                         dstAddr: UInt32BE, dstPort: UInt16BE) -> (IPAddress, UInt16)? {
        var outAddr: UInt32 = 0
        var outPort: UInt16 = 0
        let rc = pf_original_dst_v4(pfFD, srcAddr.value, srcPort.value,
                                    dstAddr.value, dstPort.value, &outAddr, &outPort)
        guard rc == 0 else { return nil }
        return (.v4(UInt32(bigEndian: outAddr)), UInt16(bigEndian: outPort))
    }

    /// Look up the pre-rdr destination for an accepted, redirected IPv6 TCP connection.
    static func lookupV6(pfFD: Int32, src16: [UInt8], srcPort: UInt16BE,
                         dst16: [UInt8], dstPort: UInt16BE) -> (IPAddress, UInt16)? {
        precondition(src16.count == 16 && dst16.count == 16)
        var out16 = [UInt8](repeating: 0, count: 16)
        var outPort: UInt16 = 0
        let rc = src16.withUnsafeBufferPointer { sp in
            dst16.withUnsafeBufferPointer { dp in
                pf_original_dst_v6(pfFD, sp.baseAddress, srcPort.value,
                                   dp.baseAddress, dstPort.value, &out16, &outPort)
            }
        }
        guard rc == 0 else { return nil }
        return (.v6(out16), UInt16(bigEndian: outPort))
    }
}
