import Foundation
import Network
import Darwin
import DrawbridgeCore

final class IntranetProber {
    private let config: DrawbridgeConfig
    private var stateMachine: IntranetStateMachine
    private let onTransition: (IntranetState) -> Void
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.drawbridge.prober")
    private var timer: DispatchSourceTimer?

    init(config: DrawbridgeConfig,
         stateMachine: IntranetStateMachine,
         onTransition: @escaping (IntranetState) -> Void) {
        self.config = config
        self.stateMachine = stateMachine
        self.onTransition = onTransition
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] _ in self?.queue.async { self?.runRound() } }
        monitor.start(queue: queue)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .seconds(max(1, config.probeIntervalSeconds)))
        t.setEventHandler { [weak self] in self?.runRound() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); monitor.cancel() }

    private func runRound() {
        let reachable = IntranetProber.anyReachable(config.probeEndpoints,
                                                    timeoutMs: config.probeTimeoutMillis,
                                                    probe: IntranetProber.tcpReachable)
        daemonLog("probe endpoints=\(config.probeEndpoints.map { "\($0.host):\($0.port)" }) reachable=\(reachable)")
        if let newState = stateMachine.record(anySucceeded: reachable) {
            daemonLog("probe transition \(newState)")
            onTransition(newState)
        }
    }

    /// Pure aggregator (injectable probe) — short-circuits on first success.
    static func anyReachable(_ endpoints: [ProbeEndpoint], timeoutMs: Int,
                             probe: (String, UInt16, Int) -> Bool) -> Bool {
        for ep in endpoints where probe(ep.host, ep.port, timeoutMs) { return true }
        return false
    }

    /// Blocking TCP connect with timeout via non-blocking socket + poll.
    static func tcpReachable(host: String, port: UInt16, timeoutMs: Int) -> Bool {
        var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC,
                             ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let info = res else { return false }
        defer { freeaddrinfo(res) }
        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        let rc = connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
        if rc == 0 { return true }
        if errno != EINPROGRESS { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeoutMs)) == 1 else { return false }
        var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 else { return false }
        return err == 0
    }
}
