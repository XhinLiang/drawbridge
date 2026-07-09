import Foundation
import DrawbridgeCore
import DrawbridgeIPC

/// Owns ONE long-lived NSXPCConnection to the daemon's Mach service for the
/// app's entire lifetime. This connection's liveness IS the arm/disarm signal
/// on the daemon side (see XPCService/DaemonController.sessionOpened/Closed):
/// while it stays open the daemon enforces; closing it (app quit) or losing it
/// (daemon crash) stops enforcement. Reconnects automatically so a daemon
/// crash self-heals for as long as the app keeps running.
@MainActor
final class XPCClient {
    enum SessionState: Equatable { case connecting, connected, disconnected }

    private let machServiceName: String
    private var connection: NSXPCConnection?
    private(set) var sessionState: SessionState = .connecting {
        didSet { if sessionState != oldValue { onStateChange?(sessionState) } }
    }
    var onStateChange: ((SessionState) -> Void)?

    init(machServiceName: String) {
        self.machServiceName = machServiceName
        connect()
    }

    private func connect() {
        sessionState = .connecting
        let c = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.invalidationHandler = { [weak self] in Task { @MainActor in self?.handleDrop() } }
        c.interruptionHandler = { [weak self] in Task { @MainActor in self?.handleDrop() } }
        c.resume()
        connection = c
        sessionState = .connected
    }

    private func handleDrop() {
        guard connection != nil else { return }
        connection?.invalidate()
        connection = nil
        sessionState = .disconnected
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.reconnectIfDisconnected()
        }
    }

    private func reconnectIfDisconnected() {
        guard connection == nil else { return }
        connect()
    }

    // MARK: - RPCs
    // All calls share the one session connection; each gets its own proxy
    // instance (cheap — same underlying connection) so a failed call resumes
    // only its own continuation instead of racing other in-flight calls.

    func status() async -> DaemonStatus? {
        await call({ p, reply in p.getStatus(reply: reply) }) {
            try? JSONDecoder().decode(DaemonStatus.self, from: $0)
        }
    }

    func getConfig() async -> DrawbridgeConfig? {
        await call({ p, reply in p.getConfig(reply: reply) }) {
            try? JSONDecoder().decode(DrawbridgeConfig.self, from: $0)
        }
    }

    func setConfig(_ cfg: DrawbridgeConfig) async -> (ok: Bool, message: String) {
        guard let data = try? JSONEncoder().encode(cfg) else { return (false, "encode failed") }
        return await withCheckedContinuation { cont in
            perform(cont, fallback: (false, "no connection")) { p, resumeOnce in
                p.setConfig(data) { ok, msg in resumeOnce((ok, msg)) }
            }
        }
    }

    func pause(seconds: Int) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            perform(cont, fallback: ()) { p, resumeOnce in
                p.pause(seconds: seconds) { _ in resumeOnce(()) }
            }
        }
    }

    func resume() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            perform(cont, fallback: ()) { p, resumeOnce in
                p.resume { _ in resumeOnce(()) }
            }
        }
    }

    func forceRefresh() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            perform(cont, fallback: ()) { p, resumeOnce in
                p.forceRefresh { _ in resumeOnce(()) }
            }
        }
    }

    private func call<T>(_ body: @escaping (DrawbridgeXPC, @escaping (Data) -> Void) -> Void,
                         decode: @escaping (Data) -> T?) async -> T? {
        await withCheckedContinuation { cont in
            perform(cont, fallback: nil) { p, resumeOnce in
                body(p) { data in resumeOnce(decode(data)) }
            }
        }
    }

    /// Gets a fresh proxy on the shared session connection and invokes `body`.
    /// The proxy's error handler resumes `cont` with `fallback` exactly once if
    /// the call can't be delivered (e.g. the connection just died); that also
    /// triggers `handleDrop()` so the session state + reconnect stay accurate.
    private func perform<T>(_ cont: CheckedContinuation<T, Never>, fallback: T,
                            _ body: (DrawbridgeXPC, @escaping (T) -> Void) -> Void) {
        guard let c = connection else { cont.resume(returning: fallback); return }
        let lock = NSLock()
        var didResume = false
        let resumeOnce: (T) -> Void = { value in
            lock.lock()
            let first = !didResume
            didResume = true
            lock.unlock()
            guard first else { return }
            cont.resume(returning: value)
        }
        guard let p = c.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            resumeOnce(fallback)
            Task { @MainActor in self?.handleDrop() }
        }) as? DrawbridgeXPC else { resumeOnce(fallback); return }
        body(p, resumeOnce)
    }
}
