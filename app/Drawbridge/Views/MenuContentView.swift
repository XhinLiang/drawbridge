import SwiftUI

/// Rendered as a native NSMenu (menuBarExtraStyle(.menu)): plain Text becomes
/// a disabled/dimmed item, Buttons become menu items with hover highlight.
struct MenuContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        statusSection
        Divider()
        if model.status?.paused == true {
            Button("恢复拦截") { Task { await model.resume() } }
        } else {
            Button("暂停 10 分钟") { Task { await model.pause(minutes: 10) } }
                .disabled(model.status == nil)
        }
        Button("编辑拦截列表 / 探测端点…") {
            SettingsWindowController.shared.show(model: model)
        }
        .keyboardShortcut(",")
        Divider()
        Button("退出 Drawbridge") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private var statusSection: some View {
        switch model.sessionState {
        case .connecting:
            Text("正在布防…")
        case .disconnected:
            Text("守护进程已断开，正在重连…")
        case .connected:
            if let s = model.status {
                Text(s.onIntranet ? "在内网 — 放行" : "不在内网 — 拦截中")
                Text("已封网段: \(s.blockedCIDRCount)")
                if s.captivePortal { Label("疑似登录页网络", systemImage: "wifi.exclamationmark") }
                if s.paused { Label("已暂停", systemImage: "pause.circle") }
            } else {
                Text("等待守护进程状态…")
            }
        }
    }
}
