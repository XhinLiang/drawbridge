import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let s = model.status
            HStack {
                Circle().fill(s?.onIntranet == true ? .green : .orange).frame(width: 8, height: 8)
                Text(s?.onIntranet == true ? "在内网 — 放行" : "不在内网 — 拦截中").font(.headline)
            }
            if let s {
                Text("已封网段: \(s.blockedCIDRCount)").font(.caption).foregroundStyle(.secondary)
                if s.captivePortal { Label("疑似登录页网络", systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                if s.paused { Label("已暂停", systemImage: "pause.circle").foregroundStyle(.yellow) }
            } else {
                Text("守护进程未连接").font(.caption).foregroundStyle(.red)
            }
            Divider()
            Button("暂停 10 分钟") { Task { await model.pause(minutes: 10) } }
            Button("恢复拦截") { Task { await model.resume() } }
            Button("编辑白名单 / 探测端点…") {
                // macOS 13-compatible way to open the Settings scene (SettingsLink is macOS 14+).
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            Divider()
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .padding(12)
        .frame(width: 260)
    }
}
