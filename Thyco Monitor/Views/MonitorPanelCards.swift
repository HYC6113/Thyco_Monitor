import AppKit
import SwiftUI

// MARK: - 顶栏

struct PanelHeaderRow: View {
    let viewModel: SystemMonitorViewModel

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }
    private var strings: MonitorStrings { MonitorStrings(language: viewModel.appLanguage) }
    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        HStack(spacing: 8) {
            PanelIconButton(systemName: "power", tint: palette.accent) {
                NSApp.terminate(nil)
            }
            .accessibilityLabel(strings.quit)

            Text(viewModel.headerSummary)
                .font(MonitorTheme.labelFont)
                .foregroundStyle(palette.secondaryText)
                .minimumScaleFactor(0.85)
                .lineLimit(1)
                .frame(maxWidth: .infinity)

            PanelIconButton(
                systemName: isDark ? "moon.fill" : "sun.max.fill",
                tint: palette.appearanceIcon
            ) {
                viewModel.dismissMenu()
                viewModel.toggleAppearance(isCurrentlyDark: isDark)
            }
            .accessibilityLabel(isDark ? strings.switchToLight : strings.switchToDark)
        }
        .frame(height: MonitorPanelLayout.headerHeight)
    }
}

// MARK: - CPU / 网络

struct CPUNetworkCard: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme) {
            VStack(alignment: .leading, spacing: CardRhythm.metricToGroupGap) {
                HStack(spacing: 0) {
                    LiveMetricBlock(value: { viewModel.cpuTemperatureDisplay }, unit: "°C", label: strings.cpuTemperature, palette: palette)

                    LiveMetricBlock(value: { viewModel.fanRPMDisplay }, unit: "rpm", label: strings.fan, palette: palette)
                }
                .frame(height: CardRhythm.metricHeaderAreaHeight, alignment: .bottom)

                VStack(spacing: 9) {
                    wifiStatusButton

                    HStack(spacing: 0) {
                        ByteMetricBlock(
                            label: strings.upload,
                            value: { viewModel.uploadSpeedDisplay },
                            palette: palette
                        )
                        .frame(maxWidth: .infinity)
                        ByteMetricBlock(
                            label: strings.download,
                            value: { viewModel.downloadSpeedDisplay },
                            palette: palette
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private var wifiStatusButton: some View {
        Button {
            SystemToolsService.openNetworkSettings()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: viewModel.wifiConnected ? "wifi" : "wifi.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(viewModel.wifiConnected ? palette.accent : palette.secondaryText)
                Text(viewModel.wifiConnected ? strings.wifiConnected : strings.wifiDisconnected)
                    .font(MonitorTheme.controlFont)
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.tertiaryText)
            }
            .frame(height: CardRhythm.controlHeight)
            .panelControlGroup(palette)
            .contentShape(MonitorTheme.controlShape)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 存储

struct StorageCard: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: CardRhythm.labelGap) {
                        Text(strings.availableSpace)
                            .font(MonitorTheme.labelFont)
                            .foregroundStyle(palette.secondaryText)

                        MetricValue(
                            value: viewModel.availableGBDisplay,
                            unit: "GB", palette: palette, spacing: 4
                        )
                    }

                    Spacer(minLength: 8)

                    Button {
                        SystemToolsService.openStorageSettings()
                    } label: {
                        Image(systemName: "internaldrive")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 22, height: 19, alignment: .topTrailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.storageSettings)
                }
                .frame(height: CardRhythm.metricHeaderAreaHeight, alignment: .bottom)

                ProgressView(value: viewModel.storageUsageFraction)
                    .progressViewStyle(PanelCapsuleProgressStyle(colorScheme: colorScheme, accent: palette.accent))
                    .frame(height: MonitorTheme.capsuleTrackHeight)
                    .padding(.top, CardRhythm.metricToGroupGap)

                HStack(spacing: 0) {
                    ByteMetricBlock(
                        label: strings.used,
                        value: { viewModel.usedStorageDisplay },
                        palette: palette,
                        alignment: .leading
                    )
                    Spacer(minLength: 12)
                    ByteMetricBlock(
                        label: strings.total,
                        value: { viewModel.totalStorageDisplay },
                        palette: palette,
                        alignment: .trailing
                    )
                }
                .padding(.top, 5)

                Spacer(minLength: 2)
                HStack {
                    Spacer(minLength: 0)
                    StorageCleanerLaunchButton(
                        appName: viewModel.storageCleanerAppName,
                        appIcon: viewModel.storageCleanerAppIcon,
                        strings: strings,
                        palette: palette,
                        onOpen: { viewModel.openStorageCleanerApp() },
                        onPick: { viewModel.pickStorageCleanerApp() },
                        onClear: { viewModel.clearStorageCleanerApp() }
                    )
                }
            }
        }
    }
}

// MARK: - 电池 / 工具

struct BatteryToolsCard: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme) {
            VStack(alignment: .leading, spacing: CardRhythm.metricToGroupGap) {
                HStack(spacing: 0) {
                    BatteryMetric(viewModel: viewModel, label: strings.batteryLevel, palette: palette)
                    LiveMetricBlock(value: { viewModel.cpuLoadDisplay }, unit: "%", label: strings.cpuLoad, palette: palette)
                }
                .frame(height: CardRhythm.metricHeaderAreaHeight, alignment: .bottom)

                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 0) {
                        ToggleRow(
                            title: strings.hideDesktop,
                            isOn: Binding(get: { viewModel.hideDesktop }, set: viewModel.updateHideDesktop),
                            palette: palette
                        )
                        CardDivider(color: palette.separator)
                        ToggleRow(
                            title: strings.cleanMode,
                            isOn: Binding(get: { viewModel.cleanMode }, set: viewModel.updateCleanMode),
                            palette: palette
                        )
                    }
                    .panelControlGroup(palette)
                    Spacer(minLength: 2)
                    TypeRacingEntryButton(palette: palette) {
                        viewModel.onPresentCompanion?(.game)
                    }
                    .padding(.leading, 8)
                }
            }
        }
    }
}

private struct BatteryMetric: View {
    let viewModel: SystemMonitorViewModel
    let label: String
    let palette: MonitorPalette

    var body: some View {
        let level = viewModel.batteryPercentage
        let charging = viewModel.isBatteryCharging
        LiveMetricBlock(
            value: { level.map(String.init) ?? "—" },
            unit: "%", label: label, palette: palette,
            valueColor: palette.batteryColor(level: level, charging: charging),
            charging: charging
        )
    }
}

// MARK: - 内存

struct MemoryCard: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme) {
            HStack(alignment: .top, spacing: 0) {
                MemoryColumn(
                    title: strings.memoryOverviewTitle,
                    entries: viewModel.memoryOverview,
                    strings: strings,
                    palette: palette
                )

                CardDivider(color: palette.separator, axis: .vertical)
                    .frame(maxHeight: .infinity)
                    .padding(.horizontal, 7)

                MemoryColumn(
                    title: strings.memoryBreakdown,
                    entries: viewModel.memoryBreakdown,
                    strings: strings,
                    palette: palette,
                    pressure: viewModel.memoryPressureLevel
                )
            }
        }
    }
}

// MARK: - 声音

struct SoundCard: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme) {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    devicePicker(.output)
                    SoundVolumeField(
                        viewModel: viewModel,
                        strings: strings,
                        colorScheme: colorScheme,
                        palette: palette
                    )
                }

                HStack(alignment: .top, spacing: 14) {
                    devicePicker(.input)
                    SoundBalanceField(
                        viewModel: viewModel,
                        strings: strings,
                        palette: palette
                    )
                }
            }
            // 标题的可见字面比下方选择框矮，两行一起上移，让分隔线两侧的留白相等。
            .offset(y: -2)
            .overlay { CardDivider(color: palette.separator) }
        }
    }

    /// 两个触发按钮的列表本体均由 ContentView 用 anchor preference 定位绘制。
    private func devicePicker(_ kind: SoundDeviceKind) -> some View {
        let isOutput = kind == .output
        let title = isOutput ? strings.outputDevice : strings.inputDevice
        let emptyPlaceholder = isOutput ? strings.noOutputDevice : strings.noInputDevice
        let labels = isOutput ? viewModel.outputLabels : viewModel.inputLabels
        let id = isOutput ? viewModel.selectedOutputDeviceID : viewModel.selectedInputDeviceID
        let selected = id == nil ? labels.first : labels.first { $0.id == id }
        let isEmpty = labels.isEmpty
        let isOpen = viewModel.activeMenu == .device(kind)

        return SoundField {
            Text(title)
                .font(MonitorTheme.labelFont)
                .foregroundStyle(palette.secondaryText)
                // 菜单覆盖标题时，避免文字笔画从菜单圆角处露出。
                .opacity(isOpen ? 0 : 1)
        } control: {
            Button {
                guard !isEmpty else { return }
                viewModel.toggleMenu(.device(kind))
            } label: {
                HStack(spacing: 6) {
                    if let selected {
                        AudioDeviceTitleText(
                            name: selected.name,
                            qualifier: selected.qualifier,
                            nameColor: palette.primaryText,
                            qualifierColor: palette.secondaryText
                        )
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(emptyPlaceholder)
                            .font(MonitorTheme.controlFont)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: CardRhythm.controlHeight, alignment: .leading)
                .background(palette.controlBackground, in: MonitorTheme.controlShape)
                .overlay {
                    if isOpen {
                        MonitorTheme.controlShape.strokeBorder(palette.accent, lineWidth: 1)
                    }
                }
                .contentShape(MonitorTheme.controlShape)
            }
            .buttonStyle(.plain)
            .help(selected?.accessibilityText ?? emptyPlaceholder)
            .accessibilityLabel(selected?.accessibilityText ?? emptyPlaceholder)
            .anchorPreference(key: PanelMenuAnchors.self, value: .bounds) { [.device(kind): $0] }
        }
    }
}

/// 设备、音量和平衡使用相同的标题高度与控件中心线。
private struct SoundField<Header: View, Control: View>: View {
    @ViewBuilder let header: Header
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            header.frame(height: 17)
            control.frame(height: CardRhythm.controlHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 音量控件只观察音量与面板活跃状态；拖动滑块不会重算整张声音卡片和设备标签。
private struct SoundVolumeField: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings
    let colorScheme: ColorScheme
    let palette: MonitorPalette

    var body: some View {
        let volume = Binding(get: { viewModel.volume }, set: viewModel.updateVolume)

        let percent = "\(Int(volume.wrappedValue.rounded()))%"
        SoundField {
            HStack(spacing: 6) {
                Text(strings.volume)
                    .font(MonitorTheme.labelFont)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                PanelValuePill(
                    text: percent,
                    colorScheme: colorScheme
                ) {
                    viewModel.toggleVolumeMute()
                }
                PanelWaveformView(
                    value: volume.wrappedValue,
                    colorScheme: colorScheme,
                    isAnimating: viewModel.isPanelActive
                )
            }
        } control: {
            PanelCapsuleSlider(
                value: volume,
                range: 0...100,
                accent: palette.accent,
                showTooltip: false,
                accessibilityLabel: strings.volume,
                accessibilityValue: percent
            )
        }
    }
}

/// 平衡控件只观察声道平衡；拖动时不会重算设备标签与上半部分控件。
private struct SoundBalanceField: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings
    let palette: MonitorPalette

    var body: some View {
        let balance = Binding(get: { viewModel.balance }, set: viewModel.updateBalance)

        SoundField {
            Text(strings.balance)
                .font(MonitorTheme.labelFont)
                .foregroundStyle(palette.secondaryText)
        } control: {
            HStack(spacing: 3) {
                PanelChannelBadge(label: "L") { viewModel.updateBalance(0) }
                    .accessibilityLabel(strings.centerBalance)

                PanelCapsuleSlider(
                    value: balance,
                    range: -50...50,
                    accent: palette.accent,
                    showTooltip: true,
                    accessibilityLabel: strings.balance,
                    accessibilityValue: "\(Int(balance.wrappedValue))",
                    accessibilityStep: 5
                )

                PanelChannelBadge(label: "R") { viewModel.updateBalance(0) }
                    .accessibilityLabel(strings.centerBalance)
            }
        }
    }
}

// MARK: - 底栏

struct PanelFooterRow: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings

    @Environment(\.colorScheme) private var colorScheme

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            LanguageSegmentedControl(
                selection: Binding(get: { viewModel.appLanguage }, set: viewModel.setAppLanguage),
                colorScheme: colorScheme
            )

            PanelIconButton(systemName: "globe", tint: palette.panelText, diameter: 21) {
                viewModel.dismissMenu()
                viewModel.onPresentCompanion?(.speedTest)
            }
            .accessibilityLabel(strings.speedTestTitle)

            PanelIconButton(
                systemName: viewModel.activeMenu == .settings ? "ellipsis.circle.fill" : "ellipsis.circle",
                tint: viewModel.activeMenu == .settings ? palette.accent : palette.panelText,
                diameter: 21
            ) {
                viewModel.toggleMenu(.settings)
            }
            .accessibilityLabel(strings.settings)
            .anchorPreference(key: PanelMenuAnchors.self, value: .bounds) { [.settings: $0] }

            Spacer(minLength: 0)

            PanelFooterStatus(viewModel: viewModel, strings: strings, colorScheme: colorScheme)
        }
        .frame(height: MonitorPanelLayout.footerHeight)
    }
}

private struct PanelFooterStatus: View {
    let viewModel: SystemMonitorViewModel
    let strings: MonitorStrings
    let colorScheme: ColorScheme

    var body: some View {
        let palette = MonitorPalette.of(colorScheme)
        if let watts = viewModel.chargingPowerDisplay {
            HStack(spacing: 4) {
                Text(strings.chargingPowerLabel)
                Text(strings.chargingPowerValue(watts))
                    .monospacedDigit()
            }
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(palette.statusGreen)
            .footerCapsuleFrame()
            .background { CardSurface(shape: Capsule(style: .circular), colorScheme: colorScheme) }
            .allowsHitTesting(false)
        } else {
            // 连续三击清除本地偏好（隐藏彩蛋）
            Text("\"MADE BY HYC\"")
                .font(.system(size: 8, weight: .medium))
                .tracking(1.0)
                .foregroundStyle(palette.panelText.opacity(0.85))
                .contentShape(Rectangle())
                .onTapGesture(count: 3) {
                    viewModel.resetAllStoredPreferences()
                }
        }
    }
}
