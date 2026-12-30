import SwiftUI

/// 主面板与测速面板共用实色背景，圆角外保留窗口透明区域。
struct PanelChromeBackground: View {
    var shape = MonitorTheme.panelShape

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = MonitorPalette.of(colorScheme)
        shape.fill(palette.panelBase)
            .overlay(shape.strokeBorder(palette.separator, lineWidth: MonitorTheme.borderLineWidth))
            .ignoresSafeArea()
    }
}
