import AppKit
import SwiftUI

struct PanelMenuAnchors: PreferenceKey {
    static let defaultValue: [PanelMenu: Anchor<CGRect>] = [:]

    static func reduce(value: inout [PanelMenu: Anchor<CGRect>], nextValue: () -> [PanelMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 面板骨架：只负责整体布局、两个浮层以及它们的临时状态。
/// 每秒刷新的指标都收在各自的卡片视图里，避免整棵视图树随指标失效。
struct ContentView: View {
    let viewModel: SystemMonitorViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var strings: MonitorStrings {
        MonitorStrings(language: viewModel.appLanguage)
    }

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeaderRow(viewModel: viewModel)
            VStack(spacing: MonitorPanelLayout.cardGap) {
                cardRow {
                    CPUNetworkCard(viewModel: viewModel, strings: strings)
                } right: {
                    StorageCard(viewModel: viewModel, strings: strings)
                }
                cardRow {
                    BatteryToolsCard(viewModel: viewModel, strings: strings)
                } right: {
                    MemoryCard(viewModel: viewModel, strings: strings)
                }
                SoundCard(viewModel: viewModel, strings: strings)
                    .frame(height: MonitorPanelLayout.soundCardHeight)
            }
            PanelFooterRow(viewModel: viewModel, strings: strings)
        }
        .padding(.horizontal, MonitorPanelLayout.inset)
        .frame(width: MonitorPanelLayout.panelWidth, height: MonitorPanelLayout.panelHeight)
        .background { PanelChromeBackground() }
        .overlayPreferenceValue(PanelMenuAnchors.self) { anchors in
            if let menu = viewModel.activeMenu, let anchor = anchors[menu] {
                GeometryReader { proxy in
                    menuOverlay(menu, at: proxy[anchor])
                }
            }
        }
        .clipShape(MonitorTheme.panelShape)
        // 监控的启停由 MonitorPanelController 随面板显隐驱动（onAppear/onDisappear
        // 在窗口 orderOut 时不可靠），确保面板隐藏时彻底停掉轮询以降低功耗。
    }
}

// MARK: - Layout

private extension ContentView {
    func cardRow(left: () -> some View, right: () -> some View) -> some View {
        HStack(spacing: MonitorPanelLayout.cardGap) {
            left().frame(width: MonitorPanelLayout.cardWidth)
            right().frame(width: MonitorPanelLayout.cardWidth)
        }
        .frame(height: MonitorPanelLayout.gridCardHeight)
    }

    func menuOverlay(_ menu: PanelMenu, at rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { viewModel.dismissMenu() }
            switch menu {
            case .settings:
                // 沿左栏和声音卡片底边对齐，完整覆盖输入设备一行。
                let height: CGFloat = 54
                let bottom = rect.midY - MonitorPanelLayout.footerHeight / 2
                PanelSettingsMenu(
                    isOn: Binding(get: { viewModel.launchAtLoginEnabled }, set: viewModel.setLaunchAtLogin),
                    title: strings.launchAtLogin, colorScheme: colorScheme, palette: palette
                )
                .frame(width: MonitorPanelLayout.cardWidth, height: height)
                .offset(x: MonitorPanelLayout.inset, y: bottom - height)
            case .device(let kind):
                let output = kind == .output
                let options = output ? viewModel.outputLabels : viewModel.inputLabels
                let height = PanelMenuList.height(optionCount: options.count)
                PanelMenuList(
                    options: options,
                    selectedID: output ? viewModel.selectedOutputDeviceID : viewModel.selectedInputDeviceID,
                    colorScheme: colorScheme,
                    palette: palette
                ) { label in
                    switch kind {
                    case .output: viewModel.selectOutputDevice(id: label.id)
                    case .input: viewModel.selectInputDevice(id: label.id)
                    }
                    viewModel.dismissMenu()
                }
                .frame(width: rect.width)
                .offset(x: rect.minX, y: max(4, rect.minY - height - 4))
            }
        }
    }
}

#Preview("Light") {
    ContentView(viewModel: .preview)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    ContentView(viewModel: .preview)
        .preferredColorScheme(.dark)
}
