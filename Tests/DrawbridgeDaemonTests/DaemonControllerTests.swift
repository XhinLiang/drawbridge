import Foundation
import Testing
@testable import DrawbridgeDaemon
import DrawbridgeCore

struct DaemonControllerTests {
    @Test func configChangeResetsControllerToFailClosed() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("drawbridge-\(UUID().uuidString).json")
        let controller = DaemonController(configURL: url,
                                          anchorName: "test",
                                          tableName: "test",
                                          dnsPort: 1,
                                          sniPort: 1,
                                          machServiceName: "test")

        controller.onTransition(.onIntranet)
        #expect(controller.status().onIntranet)
        #expect(!controller.status().blocking)

        controller.applyNewConfig(DrawbridgeConfig(
            whitelist: ["baidu.com"],
            probeEndpoints: [ProbeEndpoint(host: "192.0.2.1", port: 1)]
        ))

        #expect(!controller.status().onIntranet)
        #expect(controller.status().blocking)
    }
}
