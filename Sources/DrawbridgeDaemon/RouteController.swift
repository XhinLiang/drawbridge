import Foundation

/// Manages routes that pull specific prefixes into the utun (so their traffic is
/// captured for dropping while off-intranet), and restores them on stop.
final class RouteController {
    private let utun: String
    private var routed: Set<String> = []

    init(utun: String) { self.utun = utun }

    /// Bring the utun up with placeholder p2p addresses so routes can bind to it.
    func bringUp() {
        daemonLog("route bring-up \(utun)")
        run("/sbin/ifconfig", [utun, "10.255.0.1", "10.255.0.2", "up"])
    }

    /// Route exactly these CIDRs into the utun (adds new, removes stale).
    func route(_ cidrs: [String]) {
        let want = Set(cidrs)
        for c in want.subtracting(routed) {
            daemonLog("route add \(c) -> \(utun)")
            _ = run("/sbin/route", ["-n", "add", "-net", c, "-interface", utun])
        }
        for c in routed.subtracting(want) {
            daemonLog("route delete \(c) -> \(utun)")
            _ = run("/sbin/route", ["-n", "delete", "-net", c, "-interface", utun])
        }
        routed = want
    }

    /// Remove all routes we added (self-restoring).
    func stop() {
        for c in routed { run("/sbin/route", ["-n", "delete", "-net", c, "-interface", utun]) }
        routed.removeAll()
    }

    @discardableResult
    private func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            daemonLog("command failed status=\(p.terminationStatus) \(path) \(args.joined(separator: " "))")
        }
        return p.terminationStatus
    }
}
