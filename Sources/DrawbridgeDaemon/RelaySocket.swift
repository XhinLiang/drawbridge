import Darwin

/// Binds a socket's local source port into the daemon's reserved relay range so
/// pf's `no rdr ... from any port <range>` exemption keeps the proxies' own
/// upstream/relay connections from being re-redirected (ADR 0001).
enum RelaySocket {
    static func bindSourcePort(_ fd: Int32, low: UInt16, high: UInt16) {
        guard low <= high else { return }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        for _ in 0..<16 {
            let port = UInt16.random(in: low...high)
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            a.sin_addr.s_addr = INADDR_ANY
            let rc = withUnsafePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 { return }
        }
    }
}
