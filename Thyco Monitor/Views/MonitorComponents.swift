import CoreAudio
import SwiftUI

// MARK: - Reusable Components

/// 顶栏和底栏按钮只在悬停时显示衬底，点击范围保持固定。
struct PanelIconButton: View {
    let systemName: String
    let tint: Color
    var diameter: CGFloat = 24
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: diameter, height: diameter)
                .background(tint.opacity(isHovering ? 0.12 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

struct MonitorCard<Content: View>: View {
    let colorScheme: ColorScheme
    var cornerRadius: CGFloat = MonitorTheme.cardCornerRadius
    var inset: CGFloat = CardRhythm.inset
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(inset)
            .background {
                CardSurface(shape: MonitorTheme.continuousRect(cornerRadius), colorScheme: colorScheme)
            }
    }
}

/// 主卡片和底栏胶囊共用底色、描边和阴影。
struct CardSurface<S: InsettableShape>: View {
    let shape: S
    let colorScheme: ColorScheme

    var body: some View {
        let palette = MonitorPalette.of(colorScheme)
        shape.fill(palette.cardBase)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.08 : 0.035), radius: 1.5, y: 1)
            .overlay(shape.strokeBorder(palette.separator.opacity(0.55), lineWidth: MonitorTheme.borderLineWidth))
    }
}

struct CardDivider: View {
    let color: Color
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle().fill(color)
            .frame(width: axis == .vertical ? 0.5 : nil, height: axis == .horizontal ? 0.5 : nil)
    }
}

/// 温度、风扇、电池和 CPU 读数共用半栏。充电图标叠在数字左侧，不影响标题和数字的居中位置。
/// 在读数视图内取值，避免每秒更新触发整张卡片重新计算。
struct LiveMetricBlock: View {
    let value: () -> String
    let unit: String
    let label: String
    let palette: MonitorPalette
    var valueColor: Color?
    var charging = false

    var body: some View {
        VStack(spacing: CardRhythm.labelGap) {
            Text(label)
                .font(MonitorTheme.labelFont)
                .foregroundStyle(palette.secondaryText)
            MetricValue(value: value(), unit: unit, palette: palette, valueColor: valueColor)
                .overlay(alignment: .leading) {
                    if charging {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(valueColor ?? palette.statusGreen)
                            .frame(width: 10, height: 10)
                            .offset(x: -11)
                    }
                }
        }
        .frame(maxWidth: .infinity)
    }
}

struct MetricValue: View {
    let value: String
    let unit: String
    let palette: MonitorPalette
    var valueColor: Color?
    var spacing: CGFloat = 3

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            Text(value)
                .font(MonitorTheme.metricFont)
                .foregroundStyle(valueColor ?? palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .allowsTightening(true)
            Text(unit)
                .font(MonitorTheme.controlFont)
                .foregroundStyle(valueColor ?? palette.secondaryText)
                .fixedSize()
        }
        // 风扇转速过长时数字会缩小。按文字基线对齐，避免整行随位数上下跳。
        .alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] - 9 }
        .frame(height: 32)
    }
}

/// 保留格式化后的完整读数，只把最后的单位设为次要文字。缺少读数时原样显示占位符。
private struct ByteReading: View {
    let value: String
    let unitColor: Color

    var body: some View {
        if let space = value.lastIndex(of: " ") {
            let unit = Text(value[space...])
                .font(MonitorTheme.captionFont)
                .foregroundStyle(unitColor)
            Text("\(value[..<space])\(unit)")
        } else {
            Text(verbatim: value)
        }
    }
}

/// 上传、下载和磁盘统计使用相同的标题间距和数字基线。
struct ByteMetricBlock: View {
    let label: String
    let value: () -> String
    let palette: MonitorPalette
    var alignment: HorizontalAlignment = .center

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(label)
                .font(MonitorTheme.captionFont)
                .foregroundStyle(palette.secondaryText)
            ByteReading(value: value(), unitColor: palette.secondaryText)
                .font(MonitorTheme.readingFont)
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.83)
        }
    }
}

struct StorageCleanerLaunchButton: View {
    let appName: String?
    let appIcon: NSImage?
    let strings: MonitorStrings
    let palette: MonitorPalette
    let onOpen: () -> Void
    let onPick: () -> Void
    let onClear: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isConfigured: Bool { appName != nil }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 4) {
                iconView
                Text(appName ?? strings.pickCleanerApp)
                    .font(MonitorTheme.labelFont)
                    .foregroundStyle(isConfigured ? palette.primaryText : palette.accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 96, minHeight: CardRhythm.controlHeight)
            .background(buttonBackground, in: MonitorTheme.controlShape)
            .contentShape(MonitorTheme.controlShape)
        }
        .buttonStyle(.plain)
        .help(isConfigured ? strings.openCleanerApp : strings.pickCleanerApp)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(strings.openCleanerApp, action: onOpen)
                .disabled(!isConfigured)
            Button(strings.changeCleanerApp, action: onPick)
            if isConfigured {
                Divider()
                Button(strings.clearCleanerApp, role: .destructive, action: onClear)
            }
        }
    }

    @ViewBuilder
    private var iconView: some View {
        if let appIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 12, height: 12)
        } else {
            Image(systemName: "plus.app")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 12, height: 12)
        }
    }

    private var buttonBackground: Color {
        guard isHovering else { return palette.controlBackground }
        return colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.07)
    }
}

struct TypeRacingEntryButton: View {
    let palette: MonitorPalette
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "steeringwheel")
                    .font(.system(size: 10, weight: .semibold))
                Text("Type Racing")
                    .font(MonitorTheme.labelFont)
            }
            .foregroundStyle(isHovering ? palette.accent : palette.secondaryText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("Type Racing")
    }
}

struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    let palette: MonitorPalette

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(MonitorTheme.controlFont)
                .foregroundStyle(palette.primaryText)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .frame(height: CardRhythm.controlHeight)
    }
}

struct MemoryColumn: View {
    let title: String
    let entries: [MemoryMetric]
    let strings: MonitorStrings
    let palette: MonitorPalette
    var pressure: MemoryPressureLevel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(MonitorTheme.labelFont)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(height: 23, alignment: .leading)

            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    label(strings.memoryLabel(for: entry.key))
                    ByteReading(value: entry.value, unitColor: palette.secondaryText)
                        .font(MonitorTheme.labelFont)
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                        .fixedSize()
                }
                .frame(height: CardRhythm.memoryRowHeight)
            }
            if let pressure {
                HStack(spacing: 0) {
                    label(strings.memoryPressure)
                    Circle()
                        .fill(palette.memoryPressureColor(pressure))
                        .overlay(Circle().strokeBorder(palette.separator, lineWidth: MonitorTheme.borderLineWidth))
                        .frame(width: 8, height: 8)
                }
                .frame(height: CardRhythm.memoryRowHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.memoryPressureLabel(for: pressure))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5))
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 3)
    }
}

struct LanguageSegmentedControl: View {
    @Binding var selection: AppLanguage
    let colorScheme: ColorScheme

    var body: some View {
        let palette = MonitorPalette.of(colorScheme)
        HStack(spacing: 0) {
            ForEach(AppLanguage.allCases, id: \.self) { language in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selection = language
                    }
                } label: {
                    Text(language.segmentTitle)
                        .font(.system(size: 9, weight: selection == language ? .semibold : .medium))
                        .foregroundStyle(selection == language ? palette.primaryText : palette.panelText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if selection == language {
                                CardSurface(shape: Capsule(style: .circular), colorScheme: colorScheme)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .footerCapsuleFrame()
        .background(palette.track, in: Capsule(style: .circular))
    }
}

extension View {
    func panelControlGroup(_ palette: MonitorPalette) -> some View {
        padding(.horizontal, 8)
            .background(palette.controlBackground, in: MonitorTheme.controlShape)
    }

    /// 底栏两端保持同宽同高，切换语言或功率变化时外形不变。
    func footerCapsuleFrame() -> some View {
        frame(width: 82, height: 22)
    }

    func floatingMenuChrome(colorScheme: ColorScheme) -> some View {
        let palette = MonitorPalette.of(colorScheme)
        let shape = MonitorTheme.continuousRect(9)
        return clipShape(shape).background {
            shape.fill(palette.cardBase)
                .overlay(shape.strokeBorder(palette.separator, lineWidth: MonitorTheme.borderLineWidth))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14), radius: 7, y: 2)
        }
    }
}

// MARK: - Panel Components (Thyco 精简版风格)

struct PanelHoverTooltipBubble: View {
    let text: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(MonitorTheme.labelFont)
            .foregroundStyle(colorScheme == .dark ? Color(white: 0.12) : Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(colorScheme == .dark ? Color(white: 0.95) : Color(white: 0.18), in: MonitorTheme.minorShape)
            .overlay(
                MonitorTheme.minorShape
                    .strokeBorder(
                        Color.white.opacity(colorScheme == .dark ? 0.18 : 0.12),
                        lineWidth: MonitorTheme.borderLineWidth
                    )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.12), radius: 3, x: 0, y: 1)
            .fixedSize()
    }
}

struct PanelCapsuleSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let accent: Color
    var showTooltip: Bool = false
    let accessibilityLabel: String
    let accessibilityValue: String
    var accessibilityStep: Double = 1

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @GestureState private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            // 可点击区域比色条左右各宽 1pt，单击最靠边的像素也能取到极值。
            let inset: CGFloat = 1
            let width = max(1, geometry.size.width - 2 * inset)
            let span = range.upperBound - range.lowerBound
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let fillWidth = width * fraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(MonitorPalette.of(colorScheme).track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(accent).frame(width: fillWidth)
                    }
                    .frame(height: MonitorTheme.sliderTrackHeight)
                    .clipShape(Capsule())
                    .padding(.horizontal, inset)

                if showTooltip && (isHovering || isDragging) {
                    PanelHoverTooltipBubble(text: "\(Int(value) > 0 ? "+" : "")\(Int(value))")
                        .position(x: inset + fillWidth, y: geometry.size.height / 2 - 16)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(height: geometry.size.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard showTooltip else { return }
                withAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                    isHovering = hovering
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in
                        if showTooltip { dragging = true }
                    }
                    .onChanged { gesture in
                        let newValue = (gesture.location.x - inset) / width * span + range.lowerBound
                        value = min(max(newValue, range.lowerBound), range.upperBound)
                    }
            )
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                value = min(range.upperBound, value + accessibilityStep)
            case .decrement:
                value = max(range.lowerBound, value - accessibilityStep)
            @unknown default:
                break
            }
        }
    }
}

/// 底部「更多设置」浮层
struct PanelSettingsMenu: View {
    @Binding var isOn: Bool
    let title: String
    let colorScheme: ColorScheme
    let palette: MonitorPalette

    var body: some View {
        ToggleRow(title: title, isOn: $isOn, palette: palette)
            .padding(.horizontal, 10)
            .frame(maxHeight: .infinity)
            .floatingMenuChrome(colorScheme: colorScheme)
    }
}

/// 同名设备优先保留区分信息。极长标识从中间省略，保留开头和末尾的序号。
struct AudioDeviceTitleText: View {
    let name: String
    let qualifier: String?
    let nameColor: Color
    let qualifierColor: Color
    var nameWeight: Font.Weight = .regular

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(name)
                .font(.system(size: 11, weight: nameWeight))
                .foregroundStyle(nameColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 30, alignment: .leading)

            if let qualifier, !qualifier.isEmpty {
                Text("· \(qualifier)")
                    .font(.system(size: 10))
                    .foregroundStyle(qualifierColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
        }
    }
}

/// 与面板风格统一的设备选择下拉列表（替代系统 NSMenu 弹窗）
struct PanelMenuList: View {
    static let rowHeight = CardRhythm.controlHeight
    static let maxVisibleRows = 6

    /// 下拉列表在给定选项数下的高度（含内边距）
    static func height(optionCount: Int) -> CGFloat {
        CGFloat(min(max(optionCount, 1), maxVisibleRows)) * rowHeight + 8
    }

    let options: [AudioDeviceLabel]
    let selectedID: AudioDeviceID?
    let colorScheme: ColorScheme
    let palette: MonitorPalette
    let onSelect: (AudioDeviceLabel) -> Void

    @State private var hoveredID: AudioDeviceID?

    var body: some View {
        Group {
            if options.count > Self.maxVisibleRows {
                ScrollView(.vertical, showsIndicators: false) { rows }
                    .frame(height: Self.height(optionCount: options.count))
            } else {
                rows
            }
        }
        .floatingMenuChrome(colorScheme: colorScheme)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(options) { option in
                rowView(option)
            }
        }
        .padding(4)
    }

    private func rowView(_ option: AudioDeviceLabel) -> some View {
        let isSelected = option.id == selectedID
        let isHovered = hoveredID == option.id

        return HStack(alignment: .center, spacing: 6) {
            AudioDeviceTitleText(
                name: option.name,
                qualifier: option.qualifier,
                nameColor: palette.primaryText,
                qualifierColor: palette.secondaryText,
                nameWeight: isSelected ? .medium : .regular
            )
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: Self.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if isSelected {
                    MonitorTheme.minorShape
                        .fill(palette.accent.opacity(colorScheme == .dark ? 0.17 : 0.09))
                }
                if isHovered {
                    MonitorTheme.minorShape
                        .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05))
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredID = option.id
            } else if hoveredID == option.id {
                hoveredID = nil
            }
        }
        .onTapGesture { onSelect(option) }
        .accessibilityElement(children: .ignore)
        .help(option.accessibilityText)
        .accessibilityLabel(option.accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelect(option) }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PanelValuePill: View {
    let text: String
    let colorScheme: ColorScheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let palette = MonitorPalette.of(colorScheme)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(palette.primaryText)
                .frame(width: 38, height: 17)
                .background(palette.controlBackground, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct PanelWaveformView: View {
    let value: Double
    let colorScheme: ColorScheme
    /// 面板隐藏后停止 TimelineView，避免常驻应用在无界面时继续以 12Hz 刷新。
    var isAnimating = true

    private let barCount = 5
    private let barWidth: CGFloat = 2
    private let barSpacing: CGFloat = 2
    private let minBarHeight: CGFloat = 3
    private let maxBarHeight: CGFloat = 11
    private let containerHeight: CGFloat = 16
    private let animationSpeed: Double = 2.4

    var body: some View {
        Group {
            if value > 0 && isAnimating {
                TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { context in
                    waveformBars(phase: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                waveformBars(phase: 0)
            }
        }
        .frame(height: containerHeight)
    }

    private func waveformBars(phase: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: barSpacing) {
            ForEach(0..<barCount, id: \.self) { index in
                MonitorTheme.capsuleShape
                    .fill(barColor)
                    .frame(width: barWidth, height: barHeight(for: index, phase: phase))
            }
        }
        .frame(height: containerHeight)
    }

    private var barColor: Color {
        let baseOpacity = colorScheme == .dark ? 0.42 : 0.32
        let volumeGain = (value / 100.0) * 0.45
        return (colorScheme == .dark ? Color.white : Color.black)
            .opacity(min(baseOpacity + volumeGain, 0.85))
    }

    private func barHeight(for index: Int, phase: TimeInterval) -> CGFloat {
        guard value > 0 else { return minBarHeight }

        let volumeRatio = CGFloat(value / 100.0)
        let dynamicAmp = (maxBarHeight - minBarHeight) * max(volumeRatio, 0.45)
        let t = phase * animationSpeed
        let i = Double(index)
        let w1 = sin(t + i * 0.5)
        let w2 = cos(t * 1.5 - i * 0.3) * 0.5
        let normalized = ((w1 + w2) / 1.5 + 1.0) / 2.0
        return minBarHeight + dynamicAmp * CGFloat(normalized)
    }
}

struct PanelChannelBadge: View {
    private static let diameter: CGFloat = 18
    private static let fontSize: CGFloat = 10

    let label: String
    let onDoubleTap: () -> Void

    var body: some View {
        Text(label)
            .font(.system(size: Self.fontSize, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: Self.diameter, height: Self.diameter)
            .contentShape(Circle())
            .onTapGesture(count: 2, perform: onDoubleTap)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onDoubleTap() }
    }
}

// MARK: - Custom Styles

struct PanelCapsuleProgressStyle: ProgressViewStyle {
    let colorScheme: ColorScheme
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        let progress = configuration.fractionCompleted ?? 0
        let track = MonitorPalette.of(colorScheme).track

        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                MonitorTheme.capsuleShape
                    .fill(track)

                MonitorTheme.capsuleShape
                    .fill(accent)
                    .frame(width: max(geometry.size.width * progress, progress > 0 ? MonitorTheme.capsuleTrackHeight : 0))
            }
        }
    }
}

// MARK: - Utilities

extension Color {
    init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255
        let green = Double((hex >> 8) & 0xFF) / 255
        let blue = Double(hex & 0xFF) / 255
        self.init(red: red, green: green, blue: blue)
    }
}
