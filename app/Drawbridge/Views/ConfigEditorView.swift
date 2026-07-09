import SwiftUI
import DrawbridgeCore

/// Compact HIG-metric form: 20pt window margins, 16pt between groups,
/// 6pt label-to-control; editors are standard white text areas with a
/// hairline border; the action row sits on the window background under
/// a divider (no material bar).
struct ConfigEditorView: View {
    @EnvironmentObject var model: AppModel
    @State private var whitelistText = ""
    @State private var probesText = ""
    @State private var errors: [String] = []
    @State private var showSaved = false
    @State private var autoArmAtLogin = false
    @State private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                loginItemToggle
                Divider()
                field("需拦截域名 / 网段", hint: "每行一条：域名后缀（baidu.com）或 IP/网段（110.242.68.0/24）",
                      text: $whitelistText, height: 96)
                field("内网探测端点", hint: "每行一个 IP:port，例如 10.0.0.1:80",
                      text: $probesText, height: 64)
                if !errors.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(errors, id: \.self) {
                            Label($0, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .padding(20)
            Divider()
            saveBar
        }
        .frame(width: 480)
        .onAppear {
            load()
            autoArmAtLogin = ServiceManager.loginItemEnabled
        }
        .onChange(of: whitelistText) { _ in revalidate() }
        .onChange(of: probesText) { _ in revalidate() }
    }

    private var loginItemToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("登录时自动布防", isOn: Binding(
                get: { autoArmAtLogin },
                set: setAutoArmAtLogin
            ))
            Text("开启后登录会自动打开 Drawbridge 并开始拦截；关闭时需要手动打开 App 才会拦截，退出 App 即停止拦截。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let loginItemError {
                Label(loginItemError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func setAutoArmAtLogin(_ enabled: Bool) {
        do {
            try ServiceManager.setLoginItemEnabled(enabled)
            autoArmAtLogin = enabled
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
    }

    private func field(_ title: String, hint: String,
                       text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            TextEditor(text: text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: height)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor)))
            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var saveBar: some View {
        HStack {
            if let err = model.lastError {
                Label(err, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.footnote)
            } else if showSaved {
                Label("已保存", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.footnote)
            }
            Spacer()
            Button("保存") { Task { await save() } }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!errors.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func load() {
        guard let c = model.config else { return }
        whitelistText = c.whitelist.joined(separator: "\n")
        probesText = c.probeEndpoints.map { "\($0.host):\($0.port)" }.joined(separator: "\n")
        revalidate()
    }

    private func parsed() -> DrawbridgeConfig {
        var c = model.config ?? DrawbridgeConfig()
        c.whitelist = whitelistText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        c.probeEndpoints = probesText
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                let parts = line.trimmingCharacters(in: .whitespaces).split(separator: ":")
                guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
                return ProbeEndpoint(host: String(parts[0]), port: port)
            }
        return c
    }

    private func revalidate() { errors = parsed().validate().map { $0.description } }

    private func save() async {
        await model.saveConfig(parsed())
        guard model.lastError == nil else { return }
        showSaved = true
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        showSaved = false
    }
}
