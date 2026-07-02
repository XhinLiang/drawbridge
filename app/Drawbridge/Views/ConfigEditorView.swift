import SwiftUI
import DrawbridgeCore

struct ConfigEditorView: View {
    @EnvironmentObject var model: AppModel
    @State private var whitelistText = ""
    @State private var probesText = ""
    @State private var errors: [String] = []
    @State private var showSaved = false

    var body: some View {
        Form {
            Section {
                editor($whitelistText, height: 110)
            } header: {
                Text("白名单域名")
            } footer: {
                footnote("每行一个域名后缀，例如 baidu.com")
            }
            Section {
                editor($probesText, height: 76)
            } header: {
                Text("内网探测端点")
            } footer: {
                footnote("每行一个 IP:port，例如 10.0.0.1:80")
            }
            if !errors.isEmpty {
                Section {
                    ForEach(errors, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { saveBar }
        .frame(width: 480, height: 440)
        .onAppear(perform: load)
        .onChange(of: whitelistText) { _ in revalidate() }
        .onChange(of: probesText) { _ in revalidate() }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editor(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .frame(height: height)
    }

    private var saveBar: some View {
        HStack {
            if let err = model.lastError {
                Label(err, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if showSaved {
                Label("已保存", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            }
            Spacer()
            Button("保存") { Task { await save() } }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!errors.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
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
