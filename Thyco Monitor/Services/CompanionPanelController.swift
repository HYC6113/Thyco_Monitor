import AppKit
import SwiftUI

/// 游戏和测速各自持有一个实例。重新展示已有窗口只调整位置，保留正在进行的任务。
@MainActor
final class CompanionPanelController: NSObject, NSWindowDelegate {
    private let kind: CompanionPanelKind
    private var panel: FloatingPanel?
    private var speedTest: SpeedTestModel?
    private var escMonitor: Any?

    init(_ kind: CompanionPanelKind) {
        self.kind = kind
    }

    isolated deinit { dismiss() }

    func present(colorScheme: ColorScheme, language: AppLanguage, beside monitor: NSWindow?) {
        let frame = TypeRacingWindowLayout.frame(beside: monitor)
        let window: FloatingPanel
        if let panel {
            window = panel
            window.setFrame(frame, display: true)
        } else {
            window = FloatingPanel(role: .companion(kind), contentRect: frame)
            window.delegate = self
            panel = window
            let close: () -> Void = { [weak self] in self?.dismiss() }
            switch kind {
            case .game:
                window.host(TypeRacingGameView(language: language, colorScheme: colorScheme, onClose: close), size: frame.size)
            case .speedTest:
                let model = SpeedTestModel()
                speedTest = model
                let view = SpeedTestPanelView(language: language, colorScheme: colorScheme, model: model, onClose: close)
                window.host(view, size: frame.size)
                // 游戏由自己的按键捕获视图处理 Esc。测速仅在当前窗口为 key 时接管。
                escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
                    guard event.keyCode == 53, window?.isKeyWindow == true else { return event }
                    close()
                    return nil
                }
                model.prepare()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        guard let panel else { return }
        // 关闭时同步取消，避免等到 SwiftUI 的 onDisappear 才停网。
        speedTest?.shutdown()
        speedTest = nil
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        panel.orderOut(nil)
        panel.contentViewController = nil
        panel.delegate = nil
        self.panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        dismiss()
    }
}
