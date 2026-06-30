import SwiftUI

struct BlockLogView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(model.status?.recentBlocks ?? [], id: \.self) {
            Text($0).font(.system(.caption, design: .monospaced))
        }
        .frame(width: 420, height: 200)
        .overlay {
            if (model.status?.recentBlocks ?? []).isEmpty {
                Text("暂无拦截记录").foregroundStyle(.secondary)
            }
        }
    }
}
