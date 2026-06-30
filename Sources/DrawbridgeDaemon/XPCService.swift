import Foundation
import DrawbridgeCore
import DrawbridgeIPC

/// Validates the connecting client before honoring any request.
///
/// HARDENING REQUIRED: a production build must verify the peer's code-signing
/// identity against `clientRequirement` using `SecCodeCopyGuestWithAttributes`
/// with the connection's audit token (kSecGuestAttributeAudit). The permissive
/// DEBUG path below exists only so the daemon links and runs in development.
enum CodeSigning {
    static func client(_ connection: NSXPCConnection, satisfies requirement: String) -> Bool {
        #if DEBUG
        return true
        #else
        // TODO(spike/app): implement SecCode audit-token verification.
        return false
        #endif
    }
}

final class XPCService: NSObject, NSXPCListenerDelegate, DrawbridgeXPC {
    private let controller: DaemonController
    private let clientRequirement: String
    private let listener: NSXPCListener

    init(machServiceName: String, clientRequirement: String, controller: DaemonController) {
        self.controller = controller
        self.clientRequirement = clientRequirement
        self.listener = NSXPCListener(machServiceName: machServiceName)
        super.init()
        listener.delegate = self
    }

    func start() { listener.resume() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard CodeSigning.client(c, satisfies: clientRequirement) else { return false }
        c.exportedInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.exportedObject = self
        c.resume()
        return true
    }

    func getStatus(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(controller.status())) ?? Data())
    }
    func getConfig(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(controller.currentConfig())) ?? Data())
    }
    func setConfig(_ data: Data, reply: @escaping (Bool, String) -> Void) {
        guard let cfg = try? JSONDecoder().decode(DrawbridgeConfig.self, from: data) else {
            reply(false, "decode failed"); return
        }
        let errors = cfg.validate()
        guard errors.isEmpty else {
            reply(false, errors.map { $0.description }.joined(separator: "; ")); return
        }
        controller.applyNewConfig(cfg)
        reply(true, "")
    }
    func pause(seconds: Int, reply: @escaping (Bool) -> Void) {
        controller.pause(seconds: seconds); reply(true)
    }
    func resume(reply: @escaping (Bool) -> Void) {
        controller.resume(); reply(true)
    }
    func forceRefresh(reply: @escaping (Bool) -> Void) {
        controller.forceRefresh(); reply(true)
    }
}
