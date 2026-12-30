import Foundation

enum AppLanguage: String, CaseIterable, Hashable {
    case chs
    case eng

    var segmentTitle: String {
        switch self {
        case .chs: "CHS"
        case .eng: "ENG"
        }
    }
}

struct MonitorStrings {
    let language: AppLanguage

    var quit: String { t("退出 Thyco Monitor", "Quit Thyco Monitor") }
    var switchToDark: String { t("切换到深色模式", "Switch to dark mode") }
    var switchToLight: String { t("切换到浅色模式", "Switch to light mode") }
    var storageSettings: String { t("打开存储空间设置", "Open storage settings") }
    var settings: String { t("设置", "Settings") }
    var centerBalance: String { t("声道平衡归中", "Center audio balance") }

    var cpuTemperature: String { t("CPU 温度", "CPU Temp") }
    var fan: String { t("风扇", "Fan") }
    var upload: String { t("上传", "Upload") }
    var download: String { t("下载", "Download") }
    var wifiConnected: String { t("Wi-Fi 已连接", "Wi-Fi Connected") }
    var wifiDisconnected: String { t("Wi-Fi 未连接", "Wi-Fi Not Connected") }
    var availableSpace: String { t("可用空间", "Available") }
    var used: String { t("已用", "Used") }
    var total: String { t("总计", "Total") }
    var pickCleanerApp: String { t("选择清理工具", "Choose Cleaner") }
    var cleanerPickerPrompt: String { t("选择", "Choose") }
    var cleanerPickerMessage: String { t("选择用于清理存储空间的 App", "Choose an app to clean up storage") }
    var openCleanerApp: String { t("打开清理工具", "Open Cleaner") }
    var changeCleanerApp: String { t("更换应用", "Change App") }
    var clearCleanerApp: String { t("清除选择", "Clear Selection") }
    var batteryLevel: String { t("电量", "Battery") }
    var chargingPowerLabel: String { t("充电功率", "Chg.") }
    func chargingPowerValue(_ watts: String) -> String { "\(watts)\u{2009}W" }
    var cpuLoad: String { t("CPU 负载", "CPU Load") }
    var hideDesktop: String { t("隐藏桌面", "Hide Desktop") }
    var cleanMode: String { t("清洁模式", "Clean Mode") }
    var typeRacingDistance: String { t("行驶里程", "Distance") }
    var typeRacingReadyTitle: String { t("Type Racing", "Type Racing") }
    var typeRacingReadyHint: String { t("按空格键开始游戏", "Press Space to start") }
    var typeRacingCaughtTitle: String { t("被追上了！", "Caught!") }
    var typeRacingCaughtHint: String { t("按空格重新开始", "Press Space to retry") }
    func typeRacingBest(_ meters: Int) -> String {
        t("最佳 \(meters) m", "Best \(meters) m")
    }
    var typeRacingExitSuffix: String { t("退出游戏", "to exit") }
    var typeRacingClearSavedData: String { t("清除本地游戏记录", "Clear saved game data") }
    var cleanModeExitPrefix: String { t("按", "Press") }
    var cleanModeExitSuffix: String { t("退出", "to exit") }
    var cleanModeExitKey: String { "ESC" }
    var memoryOverviewTitle: String { t("内存概览", "Memory Overview") }
    var memoryPressure: String { t("内存压力", "Pressure") }
    var memoryBreakdown: String { t("已用细分", "Breakdown") }
    var outputDevice: String { t("输出设备", "Output") }
    var inputDevice: String { t("输入设备", "Input") }
    var volume: String { t("音量", "Volume") }
    var balance: String { t("平衡", "Balance") }
    var noOutputDevice: String { t("无输出设备", "No Output") }
    var noInputDevice: String { t("无输入设备", "No Input") }
    var launchAtLogin: String { t("开机自启动", "Launch at Login") }

    var speedTestTitle: String { t("网络测速", "Speed Test") }
    var speedTestStart: String { t("开始", "Start") }
    var speedTestTapToStop: String { t("点击停止", "Click to stop") }
    var speedTestHint: String { t("下载 · 上传 · 抖动", "Down · Up · Jitter") }
    var speedTestPing: String { t("Ping", "Ping") }
    var speedTestJitter: String { t("抖动", "Jitter") }
    var speedTestDownload: String { t("下载", "Down") }
    var speedTestUpload: String { t("上传", "Up") }
    var speedTestPhaseLatency: String { t("Ping", "Ping") }
    var speedTestPhaseDownload: String { t("下载", "Download") }
    var speedTestPhaseUpload: String { t("上传", "Upload") }
    var speedTestPhaseDone: String { t("完成", "Done") }
    var speedTestOffline: String { t("网络不可用", "No network") }
    var speedTestTimeout: String { t("连接超时", "Timed out") }
    var speedTestGenericError: String { t("测速失败", "Test failed") }
    var speedTestClose: String { t("关闭", "Close") }
    var speedTestClearServerHistory: String { t("清除测速记录", "Clear speed test history") }
    var speedTestUnitMs: String { "ms" }

    var ipInfoTitle: String { t("当前网络", "This Network") }
    var ipAddressLabel: String { "IP" }
    var ipCountryLabel: String { t("国家", "Country") }
    var ipLocationLabel: String { t("位置", "Location") }
    var ipTimezoneLabel: String { t("时区", "Time Zone") }
    var ipISPLabel: String { t("运营商", "ISP") }
    var ipNodeLabel: String { t("节点", "Node") }
    var ipLoading: String { t("正在获取网络信息", "Looking up network") }
    var ipUnavailable: String { t("暂时无法获取", "Unavailable") }
    var ipRefresh: String { t("刷新", "Refresh") }
    var ipShow: String { t("显示 IP", "Show IP") }
    var ipHide: String { t("隐藏 IP", "Hide IP") }

    func memoryPressureLabel(for level: MemoryPressureLevel) -> String {
        switch level {
        case .normal: t("内存压力：正常", "Memory Pressure: Normal")
        case .warn: t("内存压力：偏高", "Memory Pressure: High")
        case .critical: t("内存压力：严重", "Memory Pressure: Critical")
        }
    }

    func memoryLabel(for key: MemoryMetricKey) -> String {
        switch key {
        case .physicalMemory: t("物理内存", "Physical")
        case .used: t("已用", "Used")
        case .cachedFiles: t("缓存", "Cached")
        case .swapUsed: t("交换", "Swap")
        case .appMemory: t("App", "App")
        case .wiredMemory: t("联动", "Wired")
        case .compressed: t("压缩", "Compr.")
        }
    }

    private func t(_ chinese: String, _ english: String) -> String {
        language == .chs ? chinese : english
    }
}
