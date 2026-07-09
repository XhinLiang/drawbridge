import Foundation
import ServiceManagement

enum ServiceManager {
    /// Registers/approves the embedded root daemon via SMAppService. Currently
    /// unused: SMAppService.daemon() rejects ad-hoc signatures, so the
    /// personal-use install path is the plain LaunchDaemon script instead
    /// (scripts/install-daemon.sh / scripts/install.sh).
    static func daemon() -> SMAppService { SMAppService.daemon(plistName: "io.drawbridge.daemon.plist") }
    static var status: SMAppService.Status { daemon().status }
    static func register() throws { try daemon().register() }   // prompts approval in Login Items
    static func unregister() throws { try daemon().unregister() }

    /// "Open Drawbridge at login" (off by default). Registers the app itself
    /// as a login item via SMAppService.mainApp — no daemon plist involved, so
    /// unlike `daemon()` above this works fine with the ad-hoc signed build.
    /// Opening the app is what arms enforcement (see DaemonController's
    /// session-driven lifecycle), so this is how a user opts into
    /// always-armed-after-login instead of the default manual-open model.
    static var loginItemEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func setLoginItemEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
