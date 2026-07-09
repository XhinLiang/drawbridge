import Foundation
import SwiftUI
import DrawbridgeCore
import DrawbridgeIPC

@MainActor
final class AppModel: ObservableObject {
    @Published var status: DaemonStatus?
    @Published var config: DrawbridgeConfig?
    @Published var lastError: String?
    /// Mirrors XPCClient's session connection: this app being open is what
    /// arms the daemon, so this is the "is Drawbridge actually enforcing"
    /// signal the UI (menu bar icon, status text) should read.
    @Published var sessionState: XPCClient.SessionState = .connecting

    private let xpc: XPCClient
    private var pollTask: Task<Void, Never>?
    private var lastCaptiveEpisode = false

    /// Polling must start with the model: in .menu style the menu content view
    /// is not instantiated until the menu first opens, so a .task there would
    /// leave the menu bar icon stale until the first click.
    init() {
        let client = XPCClient(machServiceName: "io.drawbridge.daemon.xpc")
        xpc = client
        client.onStateChange = { [weak self] state in
            guard let self else { return }
            self.sessionState = state
            if state != .connected { self.status = nil }
        }
        sessionState = client.sessionState
        startPolling()
        Notifications.requestAuth()
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let s = await self.xpc.status()
                self.status = s
                if self.config == nil { self.config = await self.xpc.getConfig() }
                self.handleCaptive(s)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func saveConfig(_ cfg: DrawbridgeConfig) async {
        let r = await xpc.setConfig(cfg)
        lastError = r.ok ? nil : r.message
        if r.ok { config = cfg }
    }

    func pause(minutes: Int) async { await xpc.pause(seconds: minutes * 60) }
    func resume() async { await xpc.resume() }

    /// Surface the captive-portal notification once per episode; never auto-pause.
    private func handleCaptive(_ s: DaemonStatus?) {
        let active = (s?.captivePortal == true) && (s?.paused == false)
        if active && !lastCaptiveEpisode {
            Notifications.captivePortalDetected { [weak self] in Task { await self?.pause(minutes: 10) } }
        }
        lastCaptiveEpisode = active
    }
}
