import Foundation
import Darwin
import DrawbridgeCore
import DrawbridgeIPC

/// Owns every component and the single source of truth for (blocking, matcher).
///
/// TUN model (after pf's NO-GO, ADR 0002): while enforcing, a utun plus a route
/// controller pulls the accumulated whitelist prefixes into the utun while
/// off-intranet; the TunEngine RSTs connections routed in (fast-fail). On
/// intranet, all routes are removed so traffic is untouched.
///
/// Lifecycle (app-driven, on-demand — see docs/superpowers/specs/2026-07-09-
/// app-driven-on-demand-blocking-design.md): `startListening()` only publishes
/// the XPC service; no utun/routes/prober exist yet. Enforcement begins when
/// the app's session connection is accepted (`sessionOpened()`) and ends the
/// moment that connection is lost (`sessionClosed()`), at which point the
/// process exits — launchd relaunches it on-demand next time the app connects.
final class DaemonController {
    private let configURL: URL
    private let machServiceName: String
    private let onIdleExit: () -> Void

    private let lock = NSLock()
    private var config: DrawbridgeConfig
    private var matcher: DomainMatcher
    private var intranetOn = false          // fail-closed default
    private var paused = false
    private var captivePortal = false
    private var recentBlocks: [String] = []

    // Enforcement-lifecycle state: only ever touched on `lifecycleQueue`, since
    // it now starts/stops dynamically with the app's session instead of being
    // fixed for the whole process lifetime.
    private let lifecycleQueue = DispatchQueue(label: "io.drawbridge.lifecycle")
    private var enforcing = false
    private var activeSessions = 0
    private var idleExitWork: DispatchWorkItem?
    private var teardownWork: DispatchWorkItem?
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
         dnsPort: UInt16, sniPort: UInt16, machServiceName: String,
         onIdleExit: @escaping () -> Void = { exit(0) }) {
        self.configURL = configURL
        self.machServiceName = machServiceName
        self.onIdleExit = onIdleExit
        let loaded = ConfigStore.load(configURL) ?? DrawbridgeConfig()
        daemonLog("daemon init config whitelist=\(loaded.whitelist) probes=\(loaded.probeEndpoints.map { "\($0.host):\($0.port)" })")
        self.config = loaded
        self.matcher = DomainMatcher(whitelist: loaded.domainEntries)
    }

    // MARK: - lifecycle

    /// Listen-only startup: publish the XPC service and wait for the app's
    /// session to connect. Exits if no session arrives within a grace period
    /// (guards against a stray process poking the Mach service and leaving a
    /// daemon that never gets torn down).
    func startListening() {
        let service = XPCService(machServiceName: machServiceName,
                                 clientRequirement: "identifier \"io.drawbridge.app\"",
                                 controller: self)
        xpc = service
        service.start()
        lifecycleQueue.async { [weak self] in self?.scheduleIdleExitLocked() }
    }

    private func scheduleIdleExitLocked() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lifecycleQueue.async {
                guard self.activeSessions == 0 else { return }
                daemonLog("idle-exit: no session within grace period")
                self.onIdleExit()
            }
        }
        idleExitWork = work
        lifecycleQueue.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Called by XPCService when an authorized app connection is accepted.
    func sessionOpened() {
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.idleExitWork?.cancel(); self.idleExitWork = nil
            self.teardownWork?.cancel(); self.teardownWork = nil
            self.activeSessions += 1
            daemonLog("session opened, active=\(self.activeSessions)")
            if self.activeSessions == 1 { self.beginEnforcingLocked() }
        }
    }

    /// Called by XPCService when the app's connection is invalidated/interrupted.
    /// Debounces the actual teardown briefly so a fast app-side reconnect (e.g.
    /// after a daemon crash relaunch) doesn't cause a visible disarm/rearm blip.
    func sessionClosed() {
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.activeSessions = max(0, self.activeSessions - 1)
            daemonLog("session closed, active=\(self.activeSessions)")
            guard self.activeSessions == 0 else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lifecycleQueue.async {
                    guard self.activeSessions == 0 else { return }
                    self.endEnforcingLocked()
                    daemonLog("no session remains, exiting")
                    self.onIdleExit()
                }
            }
            self.teardownWork = work
            self.lifecycleQueue.asyncAfter(deadline: .now() + 2, execute: work)
        }
    }

    /// Builds the utun + engine + accumulator + prober + captive probing.
    /// Must run on `lifecycleQueue`.
    private func beginEnforcingLocked() {
        daemonLog("enforcement begin")
        enforcing = true
        lock.lock(); intranetOn = false; lock.unlock()   // fail-closed on (re)arm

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

        startCaptiveProbingLocked()
        reconcileRoutesLocked()   // fail-closed default is off-intranet → route + block
    }

    /// Tears down everything `beginEnforcingLocked()` built. Must run on
    /// `lifecycleQueue`. Route deletion + utun close are self-restoring even if
    /// this never ran (routes bound to a destroyed utun are dropped by the
    /// kernel when the fd closes), but doing it explicitly leaves no window.
    private func endEnforcingLocked() {
        daemonLog("enforcement end")
        enforcing = false
        captiveTimer?.cancel(); captiveTimer = nil
        pauseWork?.cancel(); pauseWork = nil
        prober?.stop(); prober = nil
        accum?.stop(); accum = nil
        engine?.stop(); engine = nil
        routes?.stop(); routes = nil
        tun?.close(); tun = nil
        lock.lock(); paused = false; captivePortal = false; lock.unlock()
    }

    // MARK: - state

    private func stateSnapshot() -> (blocking: Bool, matcher: DomainMatcher) {
        lock.lock(); defer { lock.unlock() }
        return (computeBlockingLocked(), matcher)
    }

    private func computeBlockingLocked() -> Bool { !intranetOn && !paused }

    /// Off-intranet → route accumulated whitelist prefixes into the utun;
    /// on-intranet/paused → remove all routes (traffic untouched). No-op while
    /// not enforcing (`routes`/`accum` are nil). Hops onto `lifecycleQueue`
    /// since it touches enforcement-lifecycle fields.
    private func reconcileRoutes(_ knownCIDRs: [CIDR]? = nil) {
        lifecycleQueue.async { [weak self] in self?.reconcileRoutesLocked(knownCIDRs) }
    }

    private func reconcileRoutesLocked(_ knownCIDRs: [CIDR]? = nil) {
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
        let count = lifecycleQueue.sync { accum?.currentCIDRs.count ?? 0 }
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

    /// Config is always persisted immediately. The prober/accumulator restart
    /// (and the resulting route reconcile) only applies while a session is
    /// enforcing; if disarmed, the new config simply takes effect on next arm.
    func applyNewConfig(_ cfg: DrawbridgeConfig) {
        daemonLog("apply config whitelist=\(cfg.whitelist) probes=\(cfg.probeEndpoints.map { "\($0.host):\($0.port)" })")
        lock.lock()
        config = cfg
        matcher = DomainMatcher(whitelist: cfg.domainEntries)
        intranetOn = false
        lock.unlock()
        try? ConfigStore.save(cfg, to: configURL)
        lifecycleQueue.async { [weak self] in
            guard let self, self.enforcing else { return }
            self.accum?.updateConfig(cfg)
            self.prober?.stop()
            let proberInstance = IntranetProber(config: cfg,
                                                stateMachine: IntranetStateMachine(successThreshold: cfg.successThreshold),
                                                onTransition: { [weak self] s in self?.onTransition(s) })
            self.prober = proberInstance
            proberInstance.start()
            self.reconcileRoutesLocked()
        }
    }

    func pause(seconds: Int) {
        lock.lock(); paused = true; lock.unlock()
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.reconcileRoutesLocked()
            let work = DispatchWorkItem { [weak self] in self?.resume() }
            self.pauseWork?.cancel()
            self.pauseWork = work
            self.lifecycleQueue.asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: work)
        }
    }

    func resume() {
        lock.lock(); paused = false; lock.unlock()
        lifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.pauseWork?.cancel(); self.pauseWork = nil
            self.reconcileRoutesLocked()
        }
    }

    func forceRefresh() {
        lifecycleQueue.async { [weak self] in self?.accum?.refreshNow() }
    }

    // MARK: - captive portal (detect + flag only; never auto-pause)

    /// Must run on `lifecycleQueue` (called from `beginEnforcingLocked()`).
    private func startCaptiveProbingLocked() {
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
