import Foundation
import Darwin
import DrawbridgeCore
import DrawbridgeIPC

/// Owns every component and the single source of truth for (blocking, matcher).
///
/// TUN model (after pf's NO-GO, ADR 0002): a persistent utun plus a route
/// controller that pulls the accumulated whitelist prefixes into the utun while
/// off-intranet; the TunEngine RSTs connections routed in (fast-fail). On
/// intranet, all routes are removed so traffic is untouched.
final class DaemonController {
    private let configURL: URL
    private let machServiceName: String

    private let lock = NSLock()
    private var config: DrawbridgeConfig
    private var matcher: DomainMatcher
    private var intranetOn = false          // fail-closed default
    private var paused = false
    private var captivePortal = false
    private var recentBlocks: [String] = []

    private var tun: TunDevice?
    private var routes: RouteController?
    private var engine: TunEngine?
    private var prober: IntranetProber?
    private var accum: IPAccumulator?
    private var xpc: XPCService?
    private var pauseWork: DispatchWorkItem?
    private let captiveQueue = DispatchQueue(label: "io.drawbridge.captive")
    private var captiveTimer: DispatchSourceTimer?

    init(configURL: URL, anchorName: String, tableName: String,
         dnsPort: UInt16, sniPort: UInt16, machServiceName: String) {
        self.configURL = configURL
        self.machServiceName = machServiceName
        let loaded = ConfigStore.load(configURL) ?? DrawbridgeConfig()
        daemonLog("daemon init config whitelist=\(loaded.whitelist) probes=\(loaded.probeEndpoints.map { "\($0.host):\($0.port)" })")
        self.config = loaded
        self.matcher = DomainMatcher(whitelist: loaded.domainEntries)
    }

    // MARK: - lifecycle

    func start() {
        // Persistent utun + engine (needs root). The engine only acts on packets
        // that routes pull in, and only while blocking (stateProvider gates it).
        if let device = TunDevice() {
            tun = device
            let rc = RouteController(utun: device.name)
            rc.bringUp()
            routes = rc
            let eng = TunEngine(tun: device,
                                stateProvider: { [weak self] in self?.stateSnapshot() ?? (false, DomainMatcher(whitelist: [])) },
                                onBlocked: { [weak self] d in self?.recordBlock(d) })
            eng.start()
            engine = eng
        } else {
            FileHandle.standardError.write(Data("drawbridge: utun create failed (need root)\n".utf8))
        }

        let accumulator = IPAccumulator(config: config) { [weak self] cidrs in self?.reconcileRoutes(cidrs) }
        accum = accumulator
        accumulator.start()

        let proberInstance = IntranetProber(config: config,
                                            stateMachine: IntranetStateMachine(successThreshold: config.successThreshold),
                                            onTransition: { [weak self] s in self?.onTransition(s) })
        prober = proberInstance
        proberInstance.start()

        let service = XPCService(machServiceName: machServiceName,
                                 clientRequirement: "identifier \"io.drawbridge.app\"",
                                 controller: self)
        xpc = service
        service.start()

        startCaptiveProbing()
        reconcileRoutes()   // fail-closed default is off-intranet → route + block
    }

    // MARK: - state

    private func stateSnapshot() -> (blocking: Bool, matcher: DomainMatcher) {
        lock.lock(); defer { lock.unlock() }
        return (computeBlockingLocked(), matcher)
    }

    private func computeBlockingLocked() -> Bool { !intranetOn && !paused }

    /// Off-intranet → route accumulated whitelist prefixes into the utun;
    /// on-intranet/paused → remove all routes (traffic untouched).
    /// Reads `accum` OUTSIDE the controller lock to avoid a lock↔queue deadlock.
    private func reconcileRoutes(_ knownCIDRs: [CIDR]? = nil) {
        let cidrs = (knownCIDRs ?? accum?.currentCIDRs ?? []).map { $0.description }
        lock.lock(); let blocking = computeBlockingLocked(); lock.unlock()
        daemonLog("reconcile blocking=\(blocking) cidrs=\(cidrs)")
        routes?.route(blocking ? cidrs : [])
    }

    func onTransition(_ newState: IntranetState) {
        lock.lock(); intranetOn = (newState == .onIntranet); lock.unlock()
        daemonLog("state transition intranetOn=\(newState == .onIntranet)")
        reconcileRoutes()
    }

    private func recordBlock(_ desc: String) {
        lock.lock(); defer { lock.unlock() }
        recentBlocks.insert(desc, at: 0)
        if recentBlocks.count > 100 { recentBlocks.removeLast() }
    }

    // MARK: - XPC-facing

    func status() -> DaemonStatus {
        let count = accum?.currentCIDRs.count ?? 0     // outside lock (queue.sync)
        lock.lock(); defer { lock.unlock() }
        return DaemonStatus(onIntranet: intranetOn,
                            blocking: computeBlockingLocked(),
                            paused: paused,
                            captivePortal: captivePortal,
                            blockedCIDRCount: count,
                            recentBlocks: recentBlocks)
    }

    func currentConfig() -> DrawbridgeConfig {
        lock.lock(); defer { lock.unlock() }
        return config
    }

    func applyNewConfig(_ cfg: DrawbridgeConfig) {
        daemonLog("apply config whitelist=\(cfg.whitelist) probes=\(cfg.probeEndpoints.map { "\($0.host):\($0.port)" })")
        lock.lock()
        config = cfg
        matcher = DomainMatcher(whitelist: cfg.domainEntries)
        intranetOn = false
        lock.unlock()
        try? ConfigStore.save(cfg, to: configURL)
        accum?.updateConfig(cfg)
        prober?.stop()
        let proberInstance = IntranetProber(config: cfg,
                                            stateMachine: IntranetStateMachine(successThreshold: cfg.successThreshold),
                                            onTransition: { [weak self] s in self?.onTransition(s) })
        prober = proberInstance
        proberInstance.start()
        reconcileRoutes()
    }

    func pause(seconds: Int) {
        lock.lock(); paused = true; lock.unlock()
        reconcileRoutes()
        let work = DispatchWorkItem { [weak self] in self?.resume() }
        pauseWork?.cancel()
        pauseWork = work
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: work)
    }

    func resume() {
        pauseWork?.cancel(); pauseWork = nil
        lock.lock(); paused = false; lock.unlock()
        reconcileRoutes()
    }

    func forceRefresh() { accum?.refreshNow() }

    // MARK: - captive portal (detect + flag only; never auto-pause)

    private func startCaptiveProbing() {
        let t = DispatchSource.makeTimerSource(queue: captiveQueue)
        t.schedule(deadline: .now() + 5, repeating: .seconds(30))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let blocking = self.stateSnapshot().blocking
            guard blocking else { self.setCaptive(false); return }
            self.setCaptive(CaptivePortal.probe() == .portal)
        }
        t.resume()
        captiveTimer = t
    }

    private func setCaptive(_ value: Bool) {
        lock.lock(); captivePortal = value; lock.unlock()
    }
}
