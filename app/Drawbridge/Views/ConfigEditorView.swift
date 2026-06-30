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
                Section {
                    ForEach(errors, id: \.self) { Text($0).foregroundStyle(.red).font(.caption) }
                }
            }
            Button("保存") { Task { await save() } }.disabled(!errors.isEmpty)
        }
        .padding(16)
        .frame(width: 420)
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
    private func save() async { await model.saveConfig(parsed()) }
}
