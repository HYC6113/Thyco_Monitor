import AppKit
import SwiftUI

// MARK: - 伴随面板（小游戏、测速）共用组件

enum CompanionPanelSymbols {
    /// 顶栏「清除记录」按钮的图标；选用当前系统实际存在的 SF Symbol。
    static let clearData: String = {
        let candidates = ["broom", "broom.fill", "eraser.fill"]
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "trash"
    }()
}

/// 两个伴随面板共用顶栏布局、拖动区域和悬浮行为。游戏保留独立的像素字体与磷光配色。
struct CompanionHeader<Trailing: View>: View {
    enum Style {
        case game
        case speedTest(MonitorPalette)
    }

    let style: Style
    let strings: MonitorStrings
    let onClose: () -> Void
    let onClear: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @State private var hoveringExit = false
    @State private var hoveringClear = false

    var body: some View {
        HStack(spacing: 8) {
            switch style {
            case .game:
                HStack(spacing: 4) {
                    exitButton(tint: TypeRacingPixelStyle.screenGlowSoft, game: true)
                    Text(strings.typeRacingExitSuffix)
                        .font(TypeRacingPixelStyle.font(size: 10))
                        .foregroundStyle(TypeRacingPixelStyle.screenGlowSoft.opacity(0.75))
                }
            case .speedTest(let palette):
                exitButton(tint: palette.primaryText, game: false)
                    .accessibilityLabel(strings.speedTestClose)
            }
            PanelWindowDragArea().frame(maxWidth: .infinity, maxHeight: .infinity)
            switch style {
            case .game:
                let glow = TypeRacingPixelStyle.screenGlowSoft
                clearButton(strings.typeRacingClearSavedData, tint: glow, hintColor: glow.opacity(0.82), game: true)
            case .speedTest(let palette):
                clearButton(strings.speedTestClearServerHistory, tint: palette.primaryText, hintColor: palette.panelText, game: false)
            }
            trailing()
        }
        .padding(.top, TypeRacingWindowLayout.panelHeaderTopInset)
        .padding(.horizontal, 14)
        .frame(height: TypeRacingWindowLayout.panelHeaderHeight, alignment: .top)
        .frame(maxWidth: .infinity)
    }

    private func exitButton(tint: Color, game: Bool) -> some View {
        Button(action: onClose) {
            Text(strings.cleanModeExitKey)
                .font(game ? TypeRacingPixelStyle.font(size: 11) : .system(size: 11, weight: .semibold))
                .foregroundStyle(tint.opacity(hoveringExit ? 1 : 0.9))
                .headerCapsule(tint: tint, hovering: hoveringExit, style: game ? .gameExit : .standard)
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .onHover { hoveringExit = $0 }
    }

    private func clearButton(_ title: String, tint: Color, hintColor: Color, game: Bool) -> some View {
        HStack(spacing: 6) {
            if hoveringClear {
                Text(title)
                    .font(game ? TypeRacingPixelStyle.font(size: 10) : .system(size: 10, weight: .medium))
                    .foregroundStyle(hintColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity)
            }
            Button(action: onClear) {
                Image(systemName: CompanionPanelSymbols.clearData)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        tint.opacity(hoveringClear ? 0.95 : 0.82),
                        tint.opacity(hoveringClear ? 0.55 : 0.42)
                    )
                    .imageScale(.medium)
                    .headerCapsule(tint: tint, hovering: hoveringClear, style: game ? .gameClear : .standard, icon: true)
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .accessibilityLabel(title)
        }
        .animation(.easeOut(duration: 0.15), value: hoveringClear)
        .onHover { hoveringClear = $0 }
    }
}

enum HeaderCapsuleStyle {
    case standard, gameExit, gameClear
}

extension View {
    func headerCapsule(tint: Color, hovering: Bool, style: HeaderCapsuleStyle = .standard, icon: Bool = false) -> some View {
        let fill: Double
        let border: Double
        switch style {
        case .standard:
            fill = hovering ? 0.12 : 0.055
            border = 0
        case .gameExit:
            fill = hovering ? 0.18 : 0.10
            border = hovering ? 0.55 : 0.40
        case .gameClear:
            fill = hovering ? 0.16 : 0.09
            border = hovering ? 0.48 : 0.34
        }
        let capsule = RoundedRectangle(cornerRadius: 10, style: .circular)
        return frame(width: icon ? 28 : nil, height: 20)
            .padding(.horizontal, icon ? 0 : 8)
            .background(capsule.fill(tint.opacity(fill)))
            .overlay {
                if border > 0 { capsule.strokeBorder(tint.opacity(border), lineWidth: 0.5) }
            }
            .clipShape(capsule)
    }
}

/// 顶栏空白处的拖动区域。
struct PanelWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> PanelWindowDragNSView {
        PanelWindowDragNSView()
    }

    func updateNSView(_ nsView: PanelWindowDragNSView, context: Context) {}
}

final class PanelWindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        // borderless + nonactivatingPanel 上 performDrag 经常被 SwiftUI hosting view 吃掉，
        // 这里按屏幕坐标自己跟踪拖动。
        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        while true {
            guard let next = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else { break }
            if next.type == .leftMouseUp { break }
            let mouse = NSEvent.mouseLocation
            window.setFrameOrigin(NSPoint(
                x: startOrigin.x + mouse.x - startMouse.x,
                y: startOrigin.y + mouse.y - startMouse.y
            ))
        }
    }
}
