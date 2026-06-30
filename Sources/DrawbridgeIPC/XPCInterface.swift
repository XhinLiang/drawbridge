import Foundation

/// Control surface exposed to the menu-bar app. Implemented by the daemon,
/// consumed by the app over an NSXPCConnection to the daemon's Mach service.
/// Lives in a shared library so both targets reference one definition.
@objc public protocol DrawbridgeXPC {
    func getStatus(reply: @escaping (Data) -> Void)
    func getConfig(reply: @escaping (Data) -> Void)
    func setConfig(_ data: Data, reply: @escaping (Bool, String) -> Void)
    func pause(seconds: Int, reply: @escaping (Bool) -> Void)
    func resume(reply: @escaping (Bool) -> Void)
    func forceRefresh(reply: @escaping (Bool) -> Void)
}

public struct DaemonStatus: Codable, Equatable {
    public var onIntranet: Bool
    public var blocking: Bool
    public var paused: Bool
    public var captivePortal: Bool
    public var blockedCIDRCount: Int
    public var recentBlocks: [String]

    public init(onIntranet: Bool, blocking: Bool, paused: Bool,
                captivePortal: Bool, blockedCIDRCount: Int, recentBlocks: [String]) {
        self.onIntranet = onIntranet
        self.blocking = blocking
        self.paused = paused
        self.captivePortal = captivePortal
        self.blockedCIDRCount = blockedCIDRCount
        self.recentBlocks = recentBlocks
    }
}
