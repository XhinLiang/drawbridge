import Foundation
import Security
import DrawbridgeCore
import DrawbridgeIPC

/// Validates the connecting client's code-signing identity against
/// `requirement` before honoring any request, so a random local process cannot
/// command the root daemon.
///
/// Uses the public `processIdentifier` + `SecCodeCopyGuestWithAttributes`
/// (kSecGuestAttributePid). A PID is theoretically reusable between the check
/// and use; auditing via the connection's audit token (kSecGuestAttributeAudit)
/// closes that race and is the recommended next hardening step.
enum CodeSigning {
    static func client(_ connection: NSXPCConnection, satisfies requirement: String) -> Bool {
        let pid = connection.processIdentifier
        guard pid > 0 else { return false }

        var code: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess,
              let guestCode = code else { return false }

        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess,
              let requirementRef = req else { return false }

        return SecCodeCheckValidity(guestCode, [], requirementRef) == errSecSuccess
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

    /// Accepting a connection here IS the arm signal: `controller.sessionOpened()`
    /// starts enforcement (if this is the first live connection), and the
    /// invalidation/interruption handlers below are the only way the daemon
    /// learns the app is gone — that's what drives `sessionClosed()` to disarm
    /// and exit. See DaemonController's lifecycle doc comment.
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard CodeSigning.client(c, satisfies: clientRequirement) else { return false }
        c.exportedInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.exportedObject = self
        c.invalidationHandler = { [weak controller] in controller?.sessionClosed() }
        c.interruptionHandler = { [weak controller] in controller?.sessionClosed() }
        c.resume()
        controller.sessionOpened()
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
