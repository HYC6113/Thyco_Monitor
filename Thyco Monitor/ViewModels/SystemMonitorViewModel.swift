import AppKit
import CoreAudio
import Foundation
import Observation

enum SoundDeviceKind: Hashable {
    case output
    case input
}

/// 主面板同一时间只有一个浮层。锚点与开关使用同一个键，避免设置和设备列表争用点击。
enum PanelMenu: Hashable {
    case device(SoundDeviceKind)
    case settings
}

enum MemoryMetricKey: Hashable {
    case physicalMemory
    case used
    case cachedFiles
    case swapUsed
    case appMemory
    case wiredMemory
    case compressed
}

/// 内存卡片里的一行：指标键 + 已格式化的数值
struct MemoryMetric: Identifiable, Equatable {
    let key: MemoryMetricKey
    let value: String

    var id: MemoryMetricKey { key }
}

@MainActor
@Observable
final class SystemMonitorViewModel {
    static let preview: SystemMonitorViewModel = {
        let viewModel = SystemMonitorViewModel(isPreview: true)
        viewModel.headerSummary = "MacBook Pro · Apple M3 Pro · macOS 15.0.0"
        viewModel.cpuTemperatureDisplay = "42"
        viewModel.fanRPMDisplay = "1,280"
        viewModel.wifiConnected = true
        viewModel.uploadSpeedDisplay = "128 KB/s"
        viewModel.downloadSpeedDisplay = "2.4 MB/s"
        viewModel.availableGBDisplay = "312"
        viewModel.usedStorageDisplay = "688 GB"
        viewModel.totalStorageDisplay = "1 TB"
        viewModel.storageUsageFraction = 0.688
        viewModel.batteryPercentage = 87
        viewModel.isBatteryCharging = true
        viewModel.chargingPowerDisplay = "45"
        viewModel.cpuLoadDisplay = "23"
        viewModel.memoryOverview = [
            MemoryMetric(key: .physicalMemory, value: "16 GB"),
            MemoryMetric(key: .used, value: "11.2 GB"),
            MemoryMetric(key: .cachedFiles, value: "2.1 GB"),
            MemoryMetric(key: .swapUsed, value: "0 B")
        ]
        viewModel.memoryBreakdown = [
            MemoryMetric(key: .appMemory, value: "4.8 GB"),
            MemoryMetric(key: .wiredMemory, value: "3.2 GB"),
            MemoryMetric(key: .compressed, value: "1.6 GB")
        ]
        viewModel.outputDevices = [AudioDevice(id: 1, name: "MacBook Pro 扬声器")]
        viewModel.inputDevices = [AudioDevice(id: 2, name: "MacBook Pro 麦克风")]
        viewModel.selectedOutputDeviceID = 1
        viewModel.selectedInputDeviceID = 2
        viewModel.volume = 62
        viewModel.balance = 0
        return viewModel
    }()

    private let isPreview: Bool
    // Header
    var headerSummary = ""

    // CPU / Network
    var cpuTemperatureDisplay = "—"
    var fanRPMDisplay = "—"
    var wifiConnected = false
    var uploadSpeedDisplay = ByteFormatting.formatBytesPerSecond(0)
    var downloadSpeedDisplay = ByteFormatting.formatBytesPerSecond(0)

    // Storage
    var availableGBDisplay = "—"
    var usedStorageDisplay = "—"
    var totalStorageDisplay = "—"
    var storageUsageFraction = 0.0
    var storageCleanerAppName: String?
    var storageCleanerAppIcon: NSImage?

    // Battery / Tools
    var batteryPercentage: Int?
    var isBatteryCharging = false
    var chargingPowerDisplay: String?
    var cpuLoadDisplay = "0"
    var hideDesktop = false
    var cleanMode = false
    private(set) var launchAtLoginEnabled = false
    var appLanguage: AppLanguage = .chs {
        didSet {
            guard oldValue != appLanguage else { return }
            refreshLabels(for: .output)
            refreshLabels(for: .input)
        }
    }
    private(set) var activeMenu: PanelMenu?
    /// 仅在面板展示并轮询指标时为 true。隐藏后仍需停止的视图动画读取此值。
    private(set) var isPanelActive = false

    // Memory
    var memoryOverview: [MemoryMetric] = []
    var memoryBreakdown: [MemoryMetric] = []
    var memoryPressureLevel: MemoryPressureLevel = .normal

    // Audio
    // 卡片和下拉列表共享同一份本地化标题。音量、平衡、选中项变化均不影响它。
    var outputDevices: [AudioDevice] = [] { didSet { refreshLabels(for: .output) } }
    var inputDevices: [AudioDevice] = [] { didSet { refreshLabels(for: .input) } }
    private(set) var outputLabels: [AudioDeviceLabel] = []
    private(set) var inputLabels: [AudioDeviceLabel] = []
    var selectedOutputDeviceID: AudioDeviceID?
    var selectedInputDeviceID: AudioDeviceID?
    var volume: Double = 0
    var balance: Double = 0

    private let scheduler = MonitorUpdateScheduler()
    private let audioManager = AudioManager()
    @ObservationIgnored private var selectedOutputUID: String?
    private var volumeBeforeMute: Double?
    /// 最近一次已知的非零音量；系统在应用外静音后仍能恢复到合理音量。
    private var lastNonZeroVolume: Double = 50
    private var desktopUpdateGeneration: UInt = 0

    var onCleanModeChange: ((Bool) -> Void)?
    var onPresentCompanion: ((CompanionPanelKind) -> Void)?

    init(isPreview: Bool = false) {
        self.isPreview = isPreview
        if !isPreview {
            appLanguage = MonitorPreferencesService.savedLanguage()
        }
        audioManager.onStateChanged = { [weak self] in
            self?.syncAudioFromManager()
        }
    }

    func startMonitoring() {
        guard !isPreview, !isPanelActive else { return }
        isPanelActive = true
        scheduler.start { [weak self] sample in
            switch sample {
            case .fast(let metrics): self?.applyFastMetrics(metrics)
            case .storage(let storage): self?.applyStorageMetrics(storage)
            case .battery(let battery): self?.applyBatteryMetrics(from: battery)
            }
        }

        update(\.headerSummary, to: SystemInfoProvider.headerSummary)
        update(\.hideDesktop, to: SystemToolsService.isDesktopHidden())

        audioManager.start()
        refreshStorageCleanerApp()
    }

    func stopMonitoring() {
        guard isPanelActive else { return }
        isPanelActive = false
        scheduler.stop()
        audioManager.stop()
    }

    func selectOutputDevice(id: AudioDeviceID) {
        audioManager.selectOutputDevice(id: id)
    }

    func selectInputDevice(id: AudioDeviceID) {
        audioManager.selectInputDevice(id: id)
    }

    func updateVolume(_ newValue: Double) {
        let effective = max(0, min(100, newValue.rounded()))
        if effective > 0 {
            lastNonZeroVolume = effective
            volumeBeforeMute = nil
        }
        audioManager.setVolume(effective)
    }

    func toggleVolumeMute() {
        if volume <= 0 {
            let scalar = audioManager.unmutedOutputVolume().flatMap { $0 > 0 ? $0 : nil }
            let restore = volumeBeforeMute ?? scalar ?? lastNonZeroVolume
            volumeBeforeMute = nil
            audioManager.setVolume(restore)
        } else {
            volumeBeforeMute = volume
            lastNonZeroVolume = volume
            audioManager.setVolume(0)
        }
    }

    func updateBalance(_ newValue: Double) {
        audioManager.applyBalance(newValue)
    }

    func updateHideDesktop(_ hidden: Bool) {
        hideDesktop = hidden
        desktopUpdateGeneration &+= 1
        let generation = desktopUpdateGeneration
        SystemToolsService.setDesktopHidden(hidden) { [weak self] actualHidden in
            Task { @MainActor [weak self] in
                guard let self, self.desktopUpdateGeneration == generation else { return }
                self.hideDesktop = actualHidden
            }
        }
    }

    func updateCleanMode(_ enabled: Bool) {
        cleanMode = enabled
        onCleanModeChange?(enabled)
    }

    func dismissCleanMode() {
        guard cleanMode else { return }
        cleanMode = false
        onCleanModeChange?(false)
    }

    func refreshStorageCleanerApp() {
        displayCleanerApp(StorageCleanerAppService.savedApp())
    }

    private func displayCleanerApp(_ app: StorageCleanerAppInfo?) {
        storageCleanerAppName = app?.name
        storageCleanerAppIcon = app?.icon
    }

    func openStorageCleanerApp() {
        Task {
            guard let app = StorageCleanerAppService.savedApp()
                ?? StorageCleanerAppService.pickApp(language: appLanguage) else { return }
            displayCleanerApp(app)
            if !(await StorageCleanerAppService.openApp(app)) {
                refreshStorageCleanerApp()
            }
        }
    }

    func pickStorageCleanerApp() {
        guard let app = StorageCleanerAppService.pickApp(language: appLanguage) else { return }
        displayCleanerApp(app)
    }

    func clearStorageCleanerApp() {
        StorageCleanerAppService.clearApp()
        refreshStorageCleanerApp()
    }

    func resetAllStoredPreferences() {
        MonitorPreferencesService.clearAll()
        StorageCleanerAppService.clearApp()
        SpeedTestServerHistory().clear()

        appLanguage = .chs
        MonitorPreferencesService.applySystemAppearance()

        refreshStorageCleanerApp()
        volumeBeforeMute = nil
    }

    func setAppLanguage(_ language: AppLanguage) {
        appLanguage = language
        MonitorPreferencesService.saveLanguage(language)
    }

    func toggleAppearance(isCurrentlyDark: Bool) {
        let next: MonitorAppearance = isCurrentlyDark ? .light : .dark
        MonitorPreferencesService.saveAppearance(next)
        MonitorPreferencesService.applyAppearance(next)
    }

    func toggleMenu(_ menu: PanelMenu) {
        if activeMenu == menu {
            dismissMenu()
            return
        }
        // 登录项只显示在设置浮层。每次打开时读取，避免阻塞主面板，也能拿到系统设置中的最新改动。
        if menu == .settings { launchAtLoginEnabled = LaunchAtLoginService.isEnabled }
        activeMenu = menu
    }

    func dismissMenu() {
        if activeMenu != nil { activeMenu = nil }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled != LaunchAtLoginService.isEnabled else {
            launchAtLoginEnabled = enabled
            return
        }
        // 用户未在系统设置中授权时 register 可能失败，直接回读真实状态。
        try? LaunchAtLoginService.setEnabled(enabled)
        launchAtLoginEnabled = LaunchAtLoginService.isEnabled
    }

    // MARK: - 指标写入

    /// `@Observable` 的 setter 无条件通知观察者；值未变时跳过赋值，对应卡片不重绘。
    private func update<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<SystemMonitorViewModel, Value>,
        to value: Value
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    private func applyFastMetrics(_ sample: FastMetricsSample) {
        update(\.cpuTemperatureDisplay, to: ByteFormatting.formatTemperature(sample.hardware.cpuTemperatureCelsius))
        update(\.fanRPMDisplay, to: ByteFormatting.formatRPM(sample.hardware.fanRPM))

        update(\.wifiConnected, to: sample.network.isWifiConnected)
        // 基线样本的差分为 0；保留上次读数直到首个有效值，避免打开面板时先闪一下 0。
        if !sample.isBaseline {
            update(\.uploadSpeedDisplay, to: sample.network.uploadDisplay)
            update(\.downloadSpeedDisplay, to: sample.network.downloadDisplay)
            update(\.cpuLoadDisplay, to: ByteFormatting.formatPercent(sample.cpu.usagePercent))
        }

        let memory = sample.memory
        update(\.memoryOverview, to: [
            MemoryMetric(key: .physicalMemory, value: memory.physicalDisplay),
            MemoryMetric(key: .used, value: memory.usedDisplay),
            MemoryMetric(key: .cachedFiles, value: memory.cachedDisplay),
            MemoryMetric(key: .swapUsed, value: memory.swapDisplay)
        ])
        update(\.memoryBreakdown, to: [
            MemoryMetric(key: .appMemory, value: memory.appDisplay),
            MemoryMetric(key: .wiredMemory, value: memory.wiredDisplay),
            MemoryMetric(key: .compressed, value: memory.compressedDisplay)
        ])
        update(\.memoryPressureLevel, to: memory.pressureLevel)

        applyBatteryMetrics(from: sample.battery)
    }

    private func applyStorageMetrics(_ storage: StorageSnapshot) {
        update(\.availableGBDisplay, to: storage.availableGBDisplay)
        update(\.usedStorageDisplay, to: storage.usedDisplay)
        update(\.totalStorageDisplay, to: storage.totalDisplay)
        update(\.storageUsageFraction, to: storage.usageFraction)
    }

    private func applyBatteryMetrics(from battery: BatterySnapshot) {
        update(\.batteryPercentage, to: battery.percentage)
        update(\.isBatteryCharging, to: battery.isCharging)
        update(\.chargingPowerDisplay, to: battery.chargingPowerDisplay)
    }

    private func refreshLabels(for kind: SoundDeviceKind) {
        let devices = kind == .output ? outputDevices : inputDevices
        let labels = AudioDeviceLabeler.labels(for: devices, language: appLanguage)
        switch kind {
        case .output: outputLabels = labels
        case .input: inputLabels = labels
        }
        if labels.isEmpty, activeMenu == .device(kind) { dismissMenu() }
    }

    private func syncAudioFromManager() {
        if selectedOutputDeviceID != audioManager.selectedOutputDeviceID || selectedOutputUID != audioManager.selectedOutputUID {
            selectedOutputUID = audioManager.selectedOutputUID
            // 上一个设备的静音前音量不能直接套到刚接入的耳机上。
            volumeBeforeMute = nil
            lastNonZeroVolume = 50
        }
        update(\.outputDevices, to: audioManager.outputDevices)
        update(\.inputDevices, to: audioManager.inputDevices)
        update(\.selectedOutputDeviceID, to: audioManager.selectedOutputDeviceID)
        update(\.selectedInputDeviceID, to: audioManager.selectedInputDeviceID)
        update(\.volume, to: audioManager.volume)
        update(\.balance, to: audioManager.balance)
        if volume > 0 {
            lastNonZeroVolume = volume
            volumeBeforeMute = nil
        }
    }
}
