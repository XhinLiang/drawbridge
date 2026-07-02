import SwiftUI

struct BlockLogView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let blocks = model.status?.recentBlocks ?? []
        Group {
            if blocks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("暂无拦截记录")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(blocks, id: \.self) {
                    Text($0).font(.system(.callout, design: .monospaced))
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .frame(width: 480, height: 360)
    }
}
