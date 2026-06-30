import Foundation
import DrawbridgeCore
import DrawbridgeIPC

/// Thin async wrapper over an NSXPCConnection to the daemon's Mach service.
final class XPCClient {
    private let machServiceName: String
    init(machServiceName: String) { self.machServiceName = machServiceName }

    private func proxy() -> (NSXPCConnection, DrawbridgeXPC)? {
        let c = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.resume()
        guard let p = c.remoteObjectProxyWithErrorHandler({ _ in }) as? DrawbridgeXPC else {
            c.invalidate(); return nil
        }
        return (c, p)
    }

    func status() async -> DaemonStatus? {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy() else { cont.resume(returning: nil); return }
            p.getStatus { data in
                cont.resume(returning: try? JSONDecoder().decode(DaemonStatus.self, from: data))
                c.invalidate()
            }
        }
    }

    func getConfig() async -> DrawbridgeConfig? {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy() else { cont.resume(returning: nil); return }
            p.getConfig { data in
                cont.resume(returning: try? JSONDecoder().decode(DrawbridgeConfig.self, from: data))
                c.invalidate()
            }
        }
    }

    func setConfig(_ cfg: DrawbridgeConfig) async -> (ok: Bool, message: String) {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy(), let data = try? JSONEncoder().encode(cfg) else {
                cont.resume(returning: (false, "no connection")); return
            }
            p.setConfig(data) { ok, msg in cont.resume(returning: (ok, msg)); c.invalidate() }
        }
    }

    func pause(seconds: Int) async { await fire { p, done in p.pause(seconds: seconds) { _ in done() } } }
    func resume() async { await fire { p, done in p.resume { _ in done() } } }
    func forceRefresh() async { await fire { p, done in p.forceRefresh { _ in done() } } }

    private func fire(_ body: @escaping (DrawbridgeXPC, @escaping () -> Void) -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            guard let (c, p) = proxy() else { cont.resume(); return }
            body(p) { cont.resume(); c.invalidate() }
        }
    }
}
