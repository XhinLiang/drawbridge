import CTunShim
import Darwin

/// A raw utun interface (created via PF_SYSTEM, root, no NetworkExtension).
/// Reads/writes IP packets, handling the 4-byte utun protocol-family header.
final class TunDevice {
    let fd: Int32
    let name: String

    init?() {
        var buf = [CChar](repeating: 0, count: 32)
        let f = tun_open(&buf, buf.count)
        guard f >= 0 else { return nil }
        self.fd = f
        self.name = String(cString: buf)
    }

    /// Read one IP packet (strips the 4-byte AF header). nil on error/EOF.
    func readPacket() -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(fd, &buf, buf.count)
        guard n > 4 else { return nil }
        return Array(buf[4..<n])
    }

    /// Write one IP packet (prepends the 4-byte AF header).
    func writePacket(_ ipPacket: [UInt8]) {
        guard let first = ipPacket.first else { return }
        let af: UInt32 = (first >> 4 == 6) ? UInt32(AF_INET6) : UInt32(AF_INET)
        let framed = TunDevice.header(af) + ipPacket
        _ = framed.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, framed.count) }
    }

    func close() { Darwin.close(fd) }

    /// The 4-byte utun protocol-family header (network byte order).
    static func header(_ af: UInt32) -> [UInt8] {
        [UInt8(af >> 24 & 0xff), UInt8(af >> 16 & 0xff), UInt8(af >> 8 & 0xff), UInt8(af & 0xff)]
    }
}
