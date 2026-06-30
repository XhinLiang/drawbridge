import Foundation

let configURL = URL(fileURLWithPath: "/Library/Application Support/Drawbridge/config.json")
let controller = DaemonController(configURL: configURL,
                                  anchorName: "drawbridge",
                                  tableName: "drawbridge_blocked",
                                  dnsPort: 53535,
                                  sniPort: 54443,
                                  machServiceName: "io.drawbridge.daemon.xpc")
controller.start()     // reconcile pf, start prober/proxies/accumulator/xpc
dispatchMain()
