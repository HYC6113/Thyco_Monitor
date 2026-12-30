import SwiftUI

/// 使用窗口的实际点数布局，让系统在当前屏幕的像素网格上排印文字与控件。
enum MonitorPanelLayout {
    static let panelWidth: CGFloat = 437
    static let inset: CGFloat = 11
    static let cardGap: CGFloat = 8
    static let headerHeight: CGFloat = 42
    static let gridCardHeight: CGFloat = 153
    static let soundCardHeight: CGFloat = 118
    static let footerHeight: CGFloat = 38

    static let cardWidth = (panelWidth - 2 * inset - cardGap) / 2
    static let panelHeight = headerHeight + 2 * gridCardHeight + 2 * cardGap
        + soundCardHeight + footerHeight
}

enum CardRhythm {
    static let inset: CGFloat = 11
    static let labelGap: CGFloat = 3
    static let controlHeight: CGFloat = 24
    static let metricHeaderAreaHeight: CGFloat = 53
    static let metricToGroupGap: CGFloat = 10
    static let memoryRowHeight: CGFloat = 27
}

enum MonitorTheme {
    static let borderLineWidth: CGFloat = 0.5
    static let cardCornerRadius: CGFloat = 12
    static let capsuleTrackHeight: CGFloat = 5
    static let sliderTrackHeight: CGFloat = 8
    static let metricFont = Font.system(size: 25.5, weight: .medium).monospacedDigit()
    static let labelFont = Font.system(size: 10, weight: .medium)
    static let captionFont = Font.system(size: 10)
    static let readingFont = Font.system(size: 11, weight: .medium).monospacedDigit()
    static let controlFont = Font.system(size: 11)

    static func continuousRect(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    static let panelShape = continuousRect(18)
    static let controlShape = continuousRect(7)
    static let minorShape = continuousRect(5)
    static let capsuleShape = Capsule()
}

/// 卡片与控件共用同一套语义色，状态优先级与外观分开处理。
struct MonitorPalette {
    let panelBase: Color
    let cardBase: Color
    let panelText: Color
    let primaryText: Color
    let secondaryText: Color
    let tertiaryText: Color
    let controlBackground: Color
    let separator: Color
    let track: Color
    let accent: Color
    let appearanceIcon: Color
    let statusGreen: Color
    let statusYellow: Color
    let statusRed: Color
    let upload: Color

    var download: Color { statusGreen }

    func memoryPressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: statusGreen
        case .warn: statusYellow
        case .critical: statusRed
        }
    }

    func batteryColor(level: Int?, charging: Bool) -> Color? {
        // 低电量时即使正在充电，数字、百分号和闪电仍一起显示红色。
        if let level, level <= 20 { return statusRed }
        return charging ? statusGreen : nil
    }

    static let dark = MonitorPalette(
        panelBase: Color(hex: 0x191A1D),
        cardBase: Color(hex: 0x292A2E),
        panelText: Color(hex: 0xE6E7ED),
        primaryText: Color(hex: 0xF5F5F7),
        secondaryText: Color(hex: 0xB8BAC2),
        tertiaryText: Color(hex: 0xA2A4AE),
        controlBackground: .white.opacity(0.075),
        separator: .white.opacity(0.10),
        track: .white.opacity(0.16),
        accent: Color(hex: 0x5AB0FF),
        appearanceIcon: Color(hex: 0xFFDE68),
        statusGreen: Color(hex: 0x40E875),
        statusYellow: Color(hex: 0xFFDE28),
        statusRed: Color(hex: 0xFF6059),
        upload: Color(hex: 0xE1ACFF)
    )

    static let light = MonitorPalette(
        panelBase: Color(hex: 0xEDEEF2),
        cardBase: .white,
        panelText: Color(hex: 0x3A3B42),
        primaryText: Color(hex: 0x202124),
        secondaryText: Color(hex: 0x60636C),
        tertiaryText: Color(hex: 0x6F717B),
        controlBackground: .black.opacity(0.05),
        separator: .black.opacity(0.10),
        track: .black.opacity(0.10),
        accent: Color(hex: 0x006EE6),
        appearanceIcon: Color(hex: 0xE88500),
        statusGreen: Color(hex: 0x1CBA55),
        statusYellow: Color(hex: 0xFFBE00),
        statusRed: Color(hex: 0xF43135),
        upload: Color(hex: 0xAB48F5)
    )

    static func of(_ colorScheme: ColorScheme) -> MonitorPalette {
        colorScheme == .dark ? .dark : .light
    }
}
