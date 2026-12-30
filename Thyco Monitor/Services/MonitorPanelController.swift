import AppKit
import SwiftUI

// MARK: - 监控面板定位计算策略

/// 独立于控制器的定位计算策略，负责菜单栏对齐与屏幕工作区约束，方便后续扩展不同的对齐方式和多屏布局。
enum MonitorPanelPositioner {
    @MainActor
    static func calculateOrigin(
        for panelSize: NSSize,
        relativeTo button: NSStatusBarButton?
    ) -> NSPoint? {
        guard let button,
              let buttonWindow = button.window,
              let buttonRect = StatusItemGeometry.screenFrame(of: button) else {
            return nil
        }

        var panelX = buttonRect.midX - panelSize.width / 2
        guard let screen = buttonWindow.screen ?? NSScreen.main else { return nil }
        let visibleFrame = screen.visibleFrame
        panelX = max(visibleFrame.minX + 8, min(panelX, visibleFrame.maxX - panelSize.width - 8))
        let panelY = visibleFrame.maxY - panelSize.height
        return NSPoint(x: panelX, y: panelY)
    }
}

// MARK: - 主监控面板控制器

/// 主监控 NSPanel 的创建、显隐动画、定位与点外关闭。
@MainActor
final class MonitorPanelController {
    enum PresentationState: Equatable {
        case hidden, presenting, visible
        case dismissing(since: ContinuousClock.Instant)

        /// 点外关闭和菜单栏开关可能来自同一次点击，50 毫秒内维持收起。
        func shouldShowOnToggle(at now: ContinuousClock.Instant) -> Bool {
            switch self {
            case .hidden: true
            case .presenting, .visible: false
            case .dismissing(let start): start.duration(to: now) > .milliseconds(50)
            }
        }
    }

    private let panelSize = NSSize(width: MonitorPanelLayout.panelWidth, height: MonitorPanelLayout.panelHeight)
    private let viewModel: SystemMonitorViewModel
    private let statusItemButton: () -> NSStatusBarButton?

    private(set) var panel: FloatingPanel?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var screenParametersObserver: NSObjectProtocol?

    private var presentationState: PresentationState = .hidden
    /// 动画事务代次，用于识别并废弃已被打断的旧动画完成回调
    private var animationToken: UInt = 0

    init(
        viewModel: SystemMonitorViewModel,
        statusItemButton: @escaping () -> NSStatusBarButton?
    ) {
        self.viewModel = viewModel
        self.statusItemButton = statusItemButton
        registerScreenProfileObserver()
    }

    isolated deinit {
        closeImmediately()
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
    }

    // MARK: - 初始化配置

    func configure() {
        guard panel == nil else { return }

        let panel = FloatingPanel(role: .monitor, contentRect: NSRect(origin: .zero, size: panelSize))
        panel.host(ContentView(viewModel: viewModel), size: panelSize, wantsLayer: true)
        self.panel = panel
    }

    // MARK: - 显隐控制接口

    func toggle() {
        guard panel != nil else { return }
        if presentationState.shouldShowOnToggle(at: .now) {
            show()
        } else {
            close()
        }
    }

    func show() {
        guard let panel else { return }
        guard presentationState != .visible else { return }
        guard let origin = currentPanelOrigin() else { return }

        // 仅在面板可见期间轮询系统指标，隐藏时彻底停掉以降低功耗
        viewModel.dismissMenu()
        viewModel.startMonitoring()

        panel.setFrameOrigin(origin)

        let startAlpha = panel.alphaValue
        if presentationState == .hidden {
            panel.alphaValue = 0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }

        presentationState = .presenting
        installClickOutsideMonitors()

        animate(panel, from: startAlpha, to: 1)
    }

    func close() {
        guard let panel, panel.isVisible, presentationState == .visible || presentationState == .presenting else { return }
        removeClickOutsideMonitors()
        presentationState = .dismissing(since: .now)
        animate(panel, from: panel.alphaValue, to: 0)
    }

    /// 反向打断时仅播放剩余距离，过期的完成回调不能停掉新一轮监控。
    private func animate(_ panel: FloatingPanel, from start: CGFloat, to target: CGFloat) {
        animationToken &+= 1
        let token = animationToken
        NSAnimationContext.runAnimationGroup { context in
            context.duration = max(0.04, 0.16 * abs(target - start))
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = target
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationToken == token else { return }
                if case .dismissing = self.presentationState {
                    self.completeClose(panel: panel)
                } else {
                    self.presentationState = .visible
                    panel.alphaValue = target
                    panel.invalidateShadow()
                }
            }
        }
    }

    /// 退出或终止时跳过动画，直接隐藏并停止轮询
    func closeImmediately() {
        animationToken &+= 1
        presentationState = .hidden
        removeClickOutsideMonitors()
        guard let panel, panel.isVisible else {
            viewModel.stopMonitoring()
            return
        }
        completeClose(panel: panel)
    }

    private func completeClose(panel: FloatingPanel) {
        panel.orderOut(nil)
        panel.alphaValue = 1
        presentationState = .hidden
        viewModel.stopMonitoring()
    }

    // MARK: - 坐标与屏幕环境

    private func currentPanelOrigin() -> NSPoint? {
        MonitorPanelPositioner.calculateOrigin(for: panelSize, relativeTo: statusItemButton())
    }

    private func registerScreenProfileObserver() {
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if let newOrigin = self.currentPanelOrigin() {
                    panel.setFrameOrigin(newOrigin)
                }
            }
        }
    }

    // MARK: - 事件监听与点外关闭优化

    private func removeClickOutsideMonitors() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func installClickOutsideMonitors() {
        removeClickOutsideMonitors()

        // 全局监视器：在其他应用程序中发生点击时触发
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.handleOutsideClick(global: true)
        }

        // 本地监视器：在本应用程序内发生的点击和按键
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            // 选择清理 App 等模态面板期间，不要让主面板的点外关闭逻辑吞掉面板内点击。
            guard NSApp.modalWindow == nil else { return event }
            switch event.type {
            case .keyDown where event.keyCode == 53: // Esc
                // 仅主面板处于关键窗口或可见且无其他窗口接管焦点时关闭，避免抢走小游戏 Esc
                guard let panel = self.panel, panel.isKeyWindow else { return event }
                self.close()
                return nil
            case .leftMouseDown, .rightMouseDown:
                // 点击主面板本身时放行。点在测速或小游戏上按点外处理，收起主面板。
                if event.window === self.panel {
                    return event
                }
                self.handleOutsideClick(global: false)
            default:
                break
            }
            return event
        }
    }

    private func handleOutsideClick(global: Bool) {
        let location = NSEvent.mouseLocation
        if global, panel?.frame.contains(location) == true { return }
        // 菜单栏图标的点击交给开关逻辑，避免重复关闭。
        if StatusItemGeometry.screenFrame(of: statusItemButton())?.contains(location) == true { return }
        close()
    }
}
