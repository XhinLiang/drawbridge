import Foundation
import DrawbridgeCore

// --- Self-test mode: `drawbridge-daemon tun-selftest <ip>` -------------------
// Create a utun, route <ip> into it, and RST every connection to it for ~40s.
// Proves the TUN interception end-to-end on the live system (scripts/finish-tun.sh).
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "tun-selftest" {
    let ip = CommandLine.arguments[2]
    guard let tun = TunDevice() else {
        FileHandle.standardError.write(Data("tun create failed (need root)\n".utf8)); exit(2)
    }
    print("utun: \(tun.name)"); fflush(stdout)
    let routes = RouteController(utun: tun.name)
    routes.bringUp()
    routes.route(["\(ip)/32"])
    let matcher = DomainMatcher(whitelist: [])   // IP-layer drop only for the selftest
    let engine = TunEngine(tun: tun,
                           stateProvider: { (true, matcher) },
                           onBlocked: { d in print("blocked: \(d)"); fflush(stdout) })
    engine.start()
    print("routing \(ip)/32 into \(tun.name); RST engine running"); fflush(stdout)
    let cleanup = { routes.stop(); engine.stop(); tun.close() }
    signal(SIGTERM) { _ in exit(0) }
    atexit { }
    DispatchQueue.global().asyncAfter(deadline: .now() + 40) {
        cleanup(); print("selftest done"); fflush(stdout); exit(0)
    }
    dispatchMain()
}

// --- Normal daemon ----------------------------------------------------------
let configURL = URL(fileURLWithPath: "/Library/Application Support/Drawbridge/config.json")
let controller = DaemonController(configURL: configURL,
                                  anchorName: "drawbridge",
                                  tableName: "drawbridge_blocked",
                                  dnsPort: 53535,
                                  sniPort: 54443,
                                  machServiceName: "io.drawbridge.daemon.xpc")
controller.startListening()
dispatchMain()
