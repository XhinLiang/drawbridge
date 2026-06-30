import Foundation
import ServiceManagement

/// Registers/approves the embedded root daemon via SMAppService.
enum ServiceManager {
    static func daemon() -> SMAppService { SMAppService.daemon(plistName: "io.drawbridge.daemon.plist") }
    static var status: SMAppService.Status { daemon().status }
    static func register() throws { try daemon().register() }   // prompts approval in Login Items
    static func unregister() throws { try daemon().unregister() }
}
