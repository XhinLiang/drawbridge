import Foundation
import Darwin
import DrawbridgeCore
import DrawbridgeIPC

/// Owns every component and the single source of truth for the current
/// `(blocking, matcher)` state. Reconciles pf to a known-good state on launch,
/// applies pf on every intranet transition (killing in-flight connections when
/// going off-intranet), and serves status/config to the XPC layer.
final class DaemonController {
    private let configURL: URL
    private let anchorName: String
    private let tableName: String
    private let dnsPort: UInt16
    private let sniPort: UInt16
    private let machServiceName: String
    private let relayPortLow: UInt16 = 50000   // reserved relay source-port range (ADR 0001)
    private let relayPortHigh: UInt16 = 50099

    private let lock = NSLock()
    private var config: DrawbridgeConfig
    private var matcher: DomainMatcher
    private var intranetOn = false          // fail-closed default
    private var paused = false
    private var captivePortal = false
    private var recentBlocks: [String] = []

    private var pfFD: Int32 = -1
    private var pf: PFController
    private var prober: IntranetProber?
    private var dns: DNSProxy?
    private var sni: SNIProxy?
    private var accum: IPAccumulator?
    private var xpc: XPCService?
    private var pauseWork: DispatchWorkItem?
    private let captiveQueue = DispatchQueue(label: "io.drawbridge.captive")
    private var captiveTimer: DispatchSourceTimer?

    init(configURL: URL, anchorName: String, tableName: String,
         dnsPort: UInt16, sniPort: UInt16, machServiceName: String) {
        self.configURL = configURL
        self.anchorName = anchorName
        self.tableName = tableName
        self.dnsPort = dnsPort
        self.sniPort = sniPort
        self.machServiceName = machServiceName
        let loaded = ConfigStore.load(configURL) ?? DrawbridgeConfig()
        self.config = loaded
        self.matcher = DomainMatcher(whitelist: loaded.whitelist)
        self.pf = PFController(anchorName: anchorName, tableName: tableName)
    }

    // MARK: - lifecycle

    func start() {
        pfFD = pf.openPF()

        // Reconcile pf to the current (fail-closed) state before serving traffic.
        reconcilePF()

        let accumulator = IPAccumulator(config: config) { [weak self] cidrs in
            self?.onTableChanged(cidrs)
        }
        accum = accumulator
        accumulator.start()

        let dnsProxy = DNSProxy(port: dnsPort,
                                relayPortLow: relayPortLow, relayPortHigh: relayPortHigh,
                                stateProvider: { [weak self] in self?.stateSnapshot() ?? (false, DomainMatcher(whitelist: [])) },
                                onLearnedIPs: { [weak self] ips in self?.accum?.learn(ips) })
        dns = dnsProxy
        dnsProxy.start()

        let sniProxy = SNIProxy(port: sniPort, pfFD: pfFD,
                                relayPortLow: relayPortLow, relayPortHigh: relayPortHigh,
                                stateProvider: { [weak self] in self?.stateSnapshot() ?? (false, DomainMatcher(whitelist: [])) },
                                isBlockedIP: { [weak self] ip in self?.accum?.contains(ip) ?? false },
                                onBlocked: { [weak self] desc in self?.recordBlock(desc) })
        sni = sniProxy
        sniProxy.start()

        var sm = IntranetStateMachine(successThreshold: config.successThreshold)
        _ = sm  // the prober owns its own copy
        let proberInstance = IntranetProber(config: config,
                                            stateMachine: IntranetStateMachine(successThreshold: config.successThreshold),
                                            onTransition: { [weak self] newState in self?.onTransition(newState) })
        prober = proberInstance
        proberInstance.start()

        let service = XPCService(machServiceName: machServiceName,
                                 clientRequirement: "identifier \"io.drawbridge.app\"",
                                 controller: self)
        xpc = service
        service.start()

        startCaptiveProbing()
    }

    // MARK: - state

    private func stateSnapshot() -> (blocking: Bool, matcher: DomainMatcher) {
        lock.lock(); defer { lock.unlock() }
        return (computeBlockingLocked(), matcher)
    }

    private func computeBlockingLocked() -> Bool { !intranetOn && !paused }

    private func renderInput(blocking: Bool) -> PFRenderInput {
        PFRenderInput(blocking: blocking, daemonUID: UInt32(getuid()),
                      dnsProxyPort: dnsPort, sniProxyPort: sniPort, blockedTableName: tableName,
                      relayPortLow: relayPortLow, relayPortHigh: relayPortHigh)
    }

    private func reconcilePF() {
        lock.lock()
        let blocking = computeBlockingLocked()
        let cidrs = accum?.currentCIDRs ?? []
        lock.unlock()
        pf.apply(renderInput(blocking: blocking))
        pf.setTable(cidrs)
    }

    private func onTransition(_ newState: IntranetState) {
        lock.lock()
        intranetOn = (newState == .onIntranet)
        let blocking = computeBlockingLocked()
        let cidrs = accum?.currentCIDRs ?? []
        lock.unlock()

        pf.apply(renderInput(blocking: blocking))
        if newState == .offIntranet {
            pf.killStates(to: cidrs)   // kill in-flight connections to whitelist prefixes
        }
    }

    private func onTableChanged(_ cidrs: [CIDR]) {
        pf.setTable(cidrs)
    }

    private func recordBlock(_ desc: String) {
        lock.lock(); defer { lock.unlock() }
        recentBlocks.insert("\(desc)", at: 0)
        if recentBlocks.count > 100 { recentBlocks.removeLast() }
    }

    // MARK: - XPC-facing

    func status() -> DaemonStatus {
        lock.lock(); defer { lock.unlock() }
        return DaemonStatus(onIntranet: intranetOn,
                            blocking: computeBlockingLocked(),
                            paused: paused,
                            captivePortal: captivePortal,
                            blockedCIDRCount: accum?.currentCIDRs.count ?? 0,
                            recentBlocks: recentBlocks)
    }

    func currentConfig() -> DrawbridgeConfig {
        lock.lock(); defer { lock.unlock() }
        return config
    }

    func applyNewConfig(_ cfg: DrawbridgeConfig) {
        lock.lock()
        config = cfg
        matcher = DomainMatcher(whitelist: cfg.whitelist)
        lock.unlock()
        try? ConfigStore.save(cfg, to: configURL)
        accum?.refreshNow()
        reconcilePF()
    }

    func pause(seconds: Int) {
        lock.lock(); paused = true; lock.unlock()
        reconcilePF()
        let work = DispatchWorkItem { [weak self] in self?.resume() }
        pauseWork?.cancel()
        pauseWork = work
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: work)
    }

    func resume() {
        pauseWork?.cancel(); pauseWork = nil
        lock.lock(); paused = false; lock.unlock()
        reconcilePF()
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
