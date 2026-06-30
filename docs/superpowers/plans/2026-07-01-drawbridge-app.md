# Drawbridge Menu-Bar App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the `Drawbridge.app` menu-bar UI: register/approve the root daemon via `SMAppService`, show live intranet/blocking status, edit & validate config (whitelist + probe endpoints), view recent blocks, one-click pause, and surface the captive-portal notification with a pause action — all over the XPC interface the daemon exposes.

**Architecture:** A SwiftUI `MenuBarExtra` app bundling the `drawbridge-daemon` executable + its launchd plist under `Contents/`. It talks to the daemon through an `NSXPCConnection` to the daemon's Mach service. It holds no policy logic; it is a thin client + installer + viewer. The daemon bundle is registered with `SMAppService.daemon`; the user approves it in System Settings → Login Items.

**Tech Stack:** Swift 5.9, SwiftUI (`MenuBarExtra`, macOS 13+), `ServiceManagement` (`SMAppService`), Foundation XPC, `UserNotifications`.

## Global Constraints

- macOS 13 floor. **Requires Xcode** to build/sign/notarize (the SPM-only environment used for Plans 1–3 cannot produce a signed app bundle). Every step here is marked `[XCODE]`.
- The app **must be code-signed**; the daemon's XPC `shouldAcceptNewConnection` rejects clients failing the code requirement, and `SMAppService.daemon` requires a signed bundle. Self-signed + manual approval is acceptable for personal use.
- The app imports `DrawbridgeCore` for the shared `DrawbridgeConfig`/`DrawbridgeStatus` types and `XPCInterface` for `DrawbridgeXPC`; it must **not** duplicate any decision logic.
- Bundle identifier: `io.drawbridge.app`; daemon label: `io.drawbridge.daemon`; Mach service: `io.drawbridge.daemon.xpc` (must match the daemon plist from Plan 3).

---

## File Structure

```
app/Drawbridge.xcodeproj                          # Xcode project (app target + embedded daemon)
app/Drawbridge/
├── DrawbridgeApp.swift                            # @main MenuBarExtra
├── AppModel.swift                                 # ObservableObject: XPC client + polled status
├── XPCClient.swift                               # NSXPCConnection wrapper
├── ServiceManager.swift                          # SMAppService register/approve/unregister
├── Views/
│   ├── MenuContentView.swift                      # status + pause + open-settings + quit
│   ├── ConfigEditorView.swift                     # whitelist + probe endpoints editor (validated)
│   └── BlockLogView.swift                         # recent blocks list
├── Notifications.swift                            # captive-portal notification + pause action
├── Info.plist                                     # LSUIElement (agent app, no dock icon)
└── Drawbridge.entitlements                        # app sandbox off / signing
```

---

## Task 1: Xcode project + embedded daemon + signing  `[XCODE]`

**Files:** `app/Drawbridge.xcodeproj`, `app/Drawbridge/Info.plist`, `app/Drawbridge/Drawbridge.entitlements`

- [ ] **Step 1:** Create a macOS App target `Drawbridge` (SwiftUI, macOS 13). Add the SPM package (`DrawbridgeCore`, `DrawbridgeDaemon`) as a local package dependency so the app links `DrawbridgeCore` and bundles the `drawbridge-daemon` executable.
- [ ] **Step 2:** Add a Copy Files build phase placing `drawbridge-daemon` at `Contents/Library/LaunchDaemons/../MacOS/` and `io.drawbridge.daemon.plist` at `Contents/Library/LaunchDaemons/io.drawbridge.daemon.plist` (the layout `SMAppService.daemon(plistName:)` expects).
- [ ] **Step 3:** `Info.plist`: set `LSUIElement = YES` (menu-bar only, no dock). `Drawbridge.entitlements`: disable App Sandbox (the app must reach the privileged daemon + register it). Set the signing identity (Developer ID or a self-signed cert) and a stable Team ID.
- [ ] **Step 4:** Build: `xcodebuild -project app/Drawbridge.xcodeproj -scheme Drawbridge build`. Expected: a signed `Drawbridge.app` bundle with the daemon embedded.
- [ ] **Step 5:** Commit.

```bash
git add app/
git commit -m "feat(app): Xcode project, embedded daemon, signing + LSUIElement"
```

---

## Task 2: XPCClient + AppModel  `[XCODE]`

**Files:** `app/Drawbridge/XPCClient.swift`, `app/Drawbridge/AppModel.swift`

**Interfaces:**
- Produces: `final class XPCClient { init(machServiceName: String); func status() async -> DaemonStatus?; func getConfig() async -> DrawbridgeConfig?; func setConfig(_:) async -> (ok: Bool, message: String); func pause(seconds: Int) async; func resume() async; func forceRefresh() async }`
- `final class AppModel: ObservableObject { @Published var status: DaemonStatus?; @Published var serviceState: SMAppService.Status; func startPolling(); ... }`

- [ ] **Step 1: Implement `XPCClient.swift`**

```swift
import Foundation
import DrawbridgeCore   // DaemonStatus, DrawbridgeConfig
// DrawbridgeXPC comes from the daemon's XPCInterface.swift (shared via the package)

final class XPCClient {
    private let machServiceName: String
    init(machServiceName: String) { self.machServiceName = machServiceName }

    private func proxy() -> (NSXPCConnection, DrawbridgeXPC)? {
        let c = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: DrawbridgeXPC.self)
        c.resume()
        guard let p = c.remoteObjectProxyWithErrorHandler({ _ in }) as? DrawbridgeXPC else { c.invalidate(); return nil }
        return (c, p)
    }

    func status() async -> DaemonStatus? {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy() else { cont.resume(returning: nil); return }
            p.getStatus { data in cont.resume(returning: try? JSONDecoder().decode(DaemonStatus.self, from: data)); c.invalidate() }
        }
    }
    func getConfig() async -> DrawbridgeConfig? {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy() else { cont.resume(returning: nil); return }
            p.getConfig { data in cont.resume(returning: try? JSONDecoder().decode(DrawbridgeConfig.self, from: data)); c.invalidate() }
        }
    }
    func setConfig(_ cfg: DrawbridgeConfig) async -> (ok: Bool, message: String) {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy(), let data = try? JSONEncoder().encode(cfg) else { cont.resume(returning: (false, "no connection")); return }
            p.setConfig(data) { ok, msg in cont.resume(returning: (ok, msg)); c.invalidate() }
        }
    }
    func pause(seconds: Int) async { await fire { p, done in p.pause(seconds: seconds) { _ in done() } } }
    func resume() async { await fire { p, done in p.resume { _ in done() } } }
    func forceRefresh() async { await fire { p, done in p.forceRefresh { _ in done() } } }

    private func fire(_ body: @escaping (DrawbridgeXPC, @escaping () -> Void) -> Void) async {
        await withCheckedContinuation { cont in
            guard let (c, p) = proxy() else { cont.resume(); return }
            body(p) { cont.resume(); c.invalidate() }
        }
    }
}
```

- [ ] **Step 2: Implement `AppModel.swift`**

```swift
import Foundation
import SwiftUI
import ServiceManagement
import DrawbridgeCore

@MainActor
final class AppModel: ObservableObject {
    @Published var status: DaemonStatus?
    @Published var config: DrawbridgeConfig?
    @Published var lastError: String?

    private let xpc = XPCClient(machServiceName: "io.drawbridge.daemon.xpc")
    private var pollTask: Task<Void, Never>?

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.status = await self?.xpc.status() ?? nil
                if self?.config == nil { self?.config = await self?.xpc.getConfig() ?? nil }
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
}
```

- [ ] **Step 3: Build** `[XCODE]` — Run: `xcodebuild ... build`. Expected: compiles.
- [ ] **Step 4: Commit**

```bash
git add app/Drawbridge/XPCClient.swift app/Drawbridge/AppModel.swift
git commit -m "feat(app): XPC client + polled AppModel"
```

---

## Task 3: ServiceManager (SMAppService register/approve)  `[XCODE]`

**Files:** `app/Drawbridge/ServiceManager.swift`

**Interfaces:** `enum ServiceManager { static func daemon() -> SMAppService; static func register() throws; static func unregister() throws; static var status: SMAppService.Status }`

- [ ] **Step 1: Implement**

```swift
import Foundation
import ServiceManagement

enum ServiceManager {
    static func daemon() -> SMAppService { SMAppService.daemon(plistName: "io.drawbridge.daemon.plist") }
    static var status: SMAppService.Status { daemon().status }
    static func register() throws { try daemon().register() }   // prompts user approval in Login Items
    static func unregister() throws { try daemon().unregister() }
}
```

- [ ] **Step 2: Build + manual approve** `[XCODE]` — run the app once; call `ServiceManager.register()`; approve in System Settings → General → Login Items. Verify `ServiceManager.status == .enabled`.
- [ ] **Step 3: Commit**

```bash
git add app/Drawbridge/ServiceManager.swift
git commit -m "feat(app): SMAppService daemon registration"
```

---

## Task 4: Menu UI (status + pause + nav)  `[XCODE]`

**Files:** `app/Drawbridge/DrawbridgeApp.swift`, `app/Drawbridge/Views/MenuContentView.swift`

- [ ] **Step 1: `DrawbridgeApp.swift`**

```swift
import SwiftUI

@main
struct DrawbridgeApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        MenuBarExtra("Drawbridge", systemImage: model.status?.blocking == true ? "lock.fill" : "lock.open") {
            MenuContentView().environmentObject(model).task { model.startPolling() }
        }
        .menuBarExtraStyle(.window)
    }
}
```

- [ ] **Step 2: `MenuContentView.swift`**

```swift
import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let s = model.status
            HStack {
                Circle().fill(s?.onIntranet == true ? .green : .orange).frame(width: 8, height: 8)
                Text(s?.onIntranet == true ? "在内网 — 放行" : "不在内网 — 拦截中")
                    .font(.headline)
            }
            if let s {
                Text("已封网段: \(s.blockedCIDRCount)").font(.caption).foregroundStyle(.secondary)
                if s.paused { Label("已暂停", systemImage: "pause.circle").foregroundStyle(.yellow) }
            } else {
                Text("守护进程未连接").font(.caption).foregroundStyle(.red)
            }
            Divider()
            Button("暂停 10 分钟") { Task { await model.pause(minutes: 10) } }
            Button("恢复拦截") { Task { await model.resume() } }
            SettingsLink { Text("编辑白名单 / 探测端点…") }
            Divider()
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .padding(12).frame(width: 260)
    }
}
```

- [ ] **Step 3: Build + run** `[XCODE]` — menu shows live status; pause/resume reflect in status within ~2s.
- [ ] **Step 4: Commit**

```bash
git add app/Drawbridge/DrawbridgeApp.swift app/Drawbridge/Views/MenuContentView.swift
git commit -m "feat(app): menu-bar UI (status, pause/resume, nav)"
```

---

## Task 5: Config editor (validated) + block log  `[XCODE]`

**Files:** `app/Drawbridge/Views/ConfigEditorView.swift`, `app/Drawbridge/Views/BlockLogView.swift`

**Interfaces:** a `Settings` scene hosting `ConfigEditorView`, which edits a local copy of `DrawbridgeConfig`, runs `cfg.validate()` live, disables Save while invalid, and calls `model.saveConfig`.

- [ ] **Step 1: `ConfigEditorView.swift`**

```swift
import SwiftUI
import DrawbridgeCore

struct ConfigEditorView: View {
    @EnvironmentObject var model: AppModel
    @State private var whitelistText = ""
    @State private var probesText = ""
    @State private var errors: [String] = []

    var body: some View {
        Form {
            Section("白名单域名(每行一个后缀)") {
                TextEditor(text: $whitelistText).frame(height: 120).font(.system(.body, design: .monospaced))
            }
            Section("内网探测端点(每行 IP:port)") {
                TextEditor(text: $probesText).frame(height: 80).font(.system(.body, design: .monospaced))
            }
            if !errors.isEmpty {
                Section { ForEach(errors, id: \.self) { Text($0).foregroundStyle(.red).font(.caption) } }
            }
            Button("保存") { Task { await save() } }.disabled(!errors.isEmpty)
        }
        .padding(16).frame(width: 420)
        .onAppear(perform: load)
        .onChange(of: whitelistText) { _ in revalidate() }
        .onChange(of: probesText) { _ in revalidate() }
    }

    private func load() {
        guard let c = model.config else { return }
        whitelistText = c.whitelist.joined(separator: "\n")
        probesText = c.probeEndpoints.map { "\($0.host):\($0.port)" }.joined(separator: "\n")
        revalidate()
    }
    private func parsed() -> DrawbridgeConfig {
        var c = model.config ?? DrawbridgeConfig()
        c.whitelist = whitelistText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        c.probeEndpoints = probesText.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: ":")
            guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
            return ProbeEndpoint(host: String(parts[0]), port: port)
        }
        return c
    }
    private func revalidate() { errors = parsed().validate().map { $0.description } }
    private func save() async { await model.saveConfig(parsed()) }
}
```

- [ ] **Step 2: `BlockLogView.swift`**

```swift
import SwiftUI

struct BlockLogView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List(model.status?.recentBlocks ?? [], id: \.self) { Text($0).font(.system(.caption, design: .monospaced)) }
            .frame(width: 420, height: 200)
            .overlay { if (model.status?.recentBlocks ?? []).isEmpty { Text("暂无拦截记录").foregroundStyle(.secondary) } }
    }
}
```

- [ ] **Step 3:** Add a `Settings { TabView { ConfigEditorView…; BlockLogView… } }` scene to `DrawbridgeApp`.
- [ ] **Step 4: Build + run** `[XCODE]` — edit whitelist/probes; invalid entries block Save with messages; valid save round-trips to the daemon (`getConfig` reflects it).
- [ ] **Step 5: Commit**

```bash
git add app/Drawbridge/Views/ConfigEditorView.swift app/Drawbridge/Views/BlockLogView.swift app/Drawbridge/DrawbridgeApp.swift
git commit -m "feat(app): validated config editor + block log"
```

---

## Task 6: Captive-portal notification + pause action  `[XCODE]`

**Files:** `app/Drawbridge/Notifications.swift`

- [ ] **Step 1: Implement**

```swift
import Foundation
import UserNotifications

enum Notifications {
    static func requestAuth() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    /// Called when daemon status reports a captive portal while off-intranet.
    static func captivePortalDetected(onPause: @escaping () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "疑似登录页网络"
        content.body = "Drawbridge 可能挡住登录页。需要的话可临时暂停拦截。"
        content.categoryIdentifier = "CAPTIVE"
        let req = UNNotificationRequest(identifier: "captive-\(UUID().uuidString)", content: content, trigger: nil)
        let pause = UNNotificationAction(identifier: "PAUSE_10", title: "暂停 10 分钟", options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "CAPTIVE", actions: [pause], intentIdentifiers: [], options: [])
        ])
        UNUserNotificationCenter.current().add(req)
        // The app's UNUserNotificationCenterDelegate maps PAUSE_10 → onPause().
    }
}
```

- [ ] **Step 2:** Wire `AppModel` to call `Notifications.captivePortalDetected` when a new status shows `portal && !paused`, debounced to once per portal episode; the delegate's `PAUSE_10` handler calls `model.pause(minutes: 10)`. **Never auto-pause.**
- [ ] **Step 3: Build + manual verify** `[XCODE]` — on a captive-portal network, the notification appears; tapping pause relaxes interception; no automatic relaxation occurs.
- [ ] **Step 4: Commit**

```bash
git add app/Drawbridge/Notifications.swift app/Drawbridge/AppModel.swift
git commit -m "feat(app): captive-portal notification with manual pause action"
```

---

## Task 7: End-to-end acceptance  `[XCODE]` + `[ROOT]`

- [ ] **Step 1:** Fresh install: launch app → register daemon → approve in Login Items → daemon runs.
- [ ] **Step 2:** Configure a real whitelist suffix + a real internal probe `IP:port`.
- [ ] **Step 3:** On intranet: whitelist domains reachable, everything normal (status green).
- [ ] **Step 4:** Off intranet (drop VPN): whitelist domains fail fast over DNS (NXDOMAIN), direct-IP, and TLS (SNI/ECH drop); non-whitelist untouched; status orange; in-flight connections to whitelist die on transition.
- [ ] **Step 5:** Kill the daemon: KeepAlive restarts it; pf reconciles; DNS still works.
- [ ] **Step 6:** Commit the acceptance log.

```bash
git add docs/acceptance-log.md
git commit -m "test(app): end-to-end acceptance log (on/off intranet, crash recovery)"
```

---

## Self-Review (against DESIGN.md)

- 菜单栏状态(在/不在内网、拦截、暂停)→ Task 4 ✅
- 配置可编辑 + 校验反馈(白名单 + 探测端点)→ Task 5 ✅
- 拦截日志查看 → Task 5 ✅
- 一键暂停 → Task 4 ✅
- captive portal 通知 + 一键手动暂停、绝不自动放松 → Task 6 ✅
- SMAppService 注册 + 登录项批准 → Tasks 1, 3 ✅
- XPC 客户端(校验由 daemon 侧做)→ Task 2 ✅

**Environment note:** all tasks require Xcode (signing + app bundle) and the end-to-end task additionally requires root + a real intranet; none are runnable in the SPM-only/non-root environment used for Plans 1–3.
```
