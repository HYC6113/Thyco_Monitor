import AppKit
import SwiftUI

/// 与 Type Racing 同尺寸的测速面板：左侧表盘，右侧当前网络身份。
struct SpeedTestPanelView: View {
    let language: AppLanguage
    let colorScheme: ColorScheme
    let model: SpeedTestModel
    let onClose: () -> Void

    @State private var isRefreshHovering = false
    @State private var isIPAddressVisible = false
    @State private var isIPVisibilityHovering = false

    private var strings: MonitorStrings { MonitorStrings(language: language) }
    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            panelChrome

            VStack(spacing: 0) {
                CompanionHeader(
                    style: .speedTest(palette), strings: strings, onClose: onClose, onClear: model.clearServerHistory
                ) {
                    identityHeader
                }
                HStack(alignment: .top, spacing: TypeRacingWindowLayout.outerPadding) {
                    SpeedTestSpeedCardView(
                        model: model,
                        strings: strings,
                        colorScheme: colorScheme
                    )
                    identityCard
                }
                // 顶栏底边到两栏顶边，补上 Type Racing 追车屏幕相对内容区的 6pt 内缩，
                // 使胶囊底边到两栏顶边的距离与胶囊底边到屏幕顶边一致。
                .padding(.top, 6)
                .padding(.horizontal, TypeRacingWindowLayout.speedTestCardInset)
                .padding(.bottom, TypeRacingWindowLayout.speedTestCardInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: TypeRacingWindowLayout.width, height: TypeRacingWindowLayout.contentHeight)
        .clipShape(
            RoundedRectangle(
                cornerRadius: TypeRacingWindowLayout.panelCornerRadius,
                style: .continuous
            )
        )
        .preferredColorScheme(colorScheme)
    }

    /// 外框连续圆角与 Type Racing 相同：20。左右栏内缩 8 后仍有 12 的连续圆角。
    private var panelChrome: some View {
        PanelChromeBackground(
            shape: RoundedRectangle(cornerRadius: TypeRacingWindowLayout.panelCornerRadius, style: .continuous)
        )
    }

    // MARK: - 网络身份

    private var identityCard: some View {
        MonitorCard(colorScheme: colorScheme, cornerRadius: TypeRacingWindowLayout.speedTestCardCornerRadius, inset: 13) {
            identityBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var identityHeader: some View {
        let tint = palette.primaryText
        return Button {
            model.loadIdentity()
        } label: {
            HStack(spacing: 4) {
                Text(strings.ipInfoTitle)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Group {
                    if model.isRefreshingIdentity {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.55)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .frame(width: 12, height: 12)
            }
            .foregroundStyle(tint.opacity(isRefreshHovering ? 1 : 0.9))
            .headerCapsule(tint: tint, hovering: isRefreshHovering)
        }
        .buttonStyle(.plain)
        .disabled(model.isRefreshingIdentity)
        .contentShape(Capsule())
        .onHover { isRefreshHovering = $0 }
        .accessibilityLabel(strings.ipRefresh)
    }

    @ViewBuilder
    private var identityBody: some View {
        if let info = model.info {
            let rows = infoRows(info)
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    identityRow(rows[index], showsDivider: index < rows.count - 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.identityState == .failed {
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                Text(strings.ipUnavailable)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Button(strings.ipRefresh) {
                    model.loadIdentity()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.accent)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                ProgressView()
                    .controlSize(.small)
                Text(strings.ipLoading)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func identityRow(_ row: IdentityRow, showsDivider: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(row.label)
                .font(MonitorTheme.captionFont)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 48, alignment: .leading)
            Text(row.value)
                .font(MonitorTheme.controlFont.monospacedDigit())
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, alignment: .trailing)
            if row.canReveal {
                Button {
                    isIPAddressVisible.toggle()
                } label: {
                    Image(systemName: isIPAddressVisible ? "eye.slash" : "eye")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.secondaryText.opacity(isIPVisibilityHovering ? 1 : 0.72))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .onHover { isIPVisibilityHovering = $0 }
                .accessibilityLabel(isIPAddressVisible ? strings.ipHide : strings.ipShow)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if showsDivider {
                CardDivider(color: palette.separator)
            }
        }
    }

    // MARK: - 文案

    private func infoRows(_ info: PublicNetworkInfo) -> [IdentityRow] {
        [
            IdentityRow(
                label: strings.ipAddressLabel,
                value: ipAddressText(info.ip),
                canReveal: display(info.ip) != "—"
            ),
            IdentityRow(label: strings.ipCountryLabel, value: countryText(info)),
            IdentityRow(label: strings.ipLocationLabel, value: locationText(info)),
            IdentityRow(label: strings.ipTimezoneLabel, value: timezoneText(info)),
            IdentityRow(label: strings.ipISPLabel, value: ispText(info)),
            IdentityRow(label: strings.ipNodeLabel, value: nodeText(info))
        ]
    }

    /// 测过速后显示实际连接的 Ookla 节点；此前只有 Cloudflare 接入点可显示。
    private func nodeText(_ info: PublicNetworkInfo) -> String {
        if let label = model.server?.label, !label.isEmpty { return label }
        return display(info.colo)
    }

    private func countryText(_ info: PublicNetworkInfo) -> String {
        let code = info.countryCode
        let chinese = code.flatMap { Locale(identifier: "zh-Hans").localizedString(forRegionCode: $0) }
        let english = code.flatMap { Locale(identifier: "en").localizedString(forRegionCode: $0) }
        if language == .chs, let chinese, !chinese.isEmpty {
            if let english, !english.isEmpty,
               english.caseInsensitiveCompare(chinese) != .orderedSame {
                return "\(chinese) \(english)"
            }
            return chinese
        }
        if let english, !english.isEmpty { return english }
        return display(info.countryName)
    }

    /// 中文界面下大陆 IP 优先用国内 IP 库的中文城市。
    private func locationText(_ info: PublicNetworkInfo) -> String {
        let candidates = if language == .chs, let chinese = info.chinese, chinese.city != nil {
            [chinese.city, chinese.province]
        } else {
            [info.city, info.region]
        }
        var parts: [String] = []
        for part in candidates {
            guard let part, !part.isEmpty else { continue }
            if parts.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) { continue }
            parts.append(part)
        }
        if !parts.isEmpty {
            return parts.joined(separator: language == .chs ? " · " : ", ")
        }
        if let latitude = info.latitude, let longitude = info.longitude {
            return String(format: "%.2f, %.2f", latitude, longitude)
        }
        return "—"
    }

    private func timezoneText(_ info: PublicNetworkInfo) -> String {
        guard let identifier = info.timeZoneID, let zone = TimeZone(identifier: identifier) else {
            return "—"
        }
        let locale = Locale(identifier: language == .chs ? "zh-Hans" : "en")
        let style: TimeZone.NameStyle = zone.isDaylightSavingTime() ? .daylightSaving : .standard
        let name = zone.localizedName(for: style, locale: locale) ?? identifier
        let seconds = zone.secondsFromGMT()
        let sign = seconds >= 0 ? "+" : "-"
        let absolute = abs(seconds)
        let hours = absolute / 3600
        let minutes = (absolute % 3600) / 60
        let utc = minutes == 0
            ? "UTC\(sign)\(hours)"
            : String(format: "UTC%@%d:%02d", sign, hours, minutes)
        return "\(name) · \(utc)"
    }

    private func ispText(_ info: PublicNetworkInfo) -> String {
        if language == .chs, let isp = info.chinese?.isp { return isp }
        if let isp = info.isp, !isp.isEmpty { return isp }
        guard let asn = info.asn, !asn.isEmpty else { return "—" }
        return asn.hasPrefix("AS") ? asn : "AS\(asn)"
    }

    private func ipAddressText(_ ip: String) -> String {
        let shown = display(ip)
        if shown == "—" || isIPAddressVisible { return shown }
        return "••••••••"
    }

    private func display(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "—" }
        return value
    }

}

/// 实时表盘与统计独立观察 `SpeedTestModel`；测速期间每秒约 8 次刷新不会带着身份卡一起重算。
private struct SpeedTestSpeedCardView: View {
    let model: SpeedTestModel
    let strings: MonitorStrings
    let colorScheme: ColorScheme

    @State private var isGaugeHovering = false

    private var palette: MonitorPalette { .of(colorScheme) }

    var body: some View {
        MonitorCard(colorScheme: colorScheme, cornerRadius: TypeRacingWindowLayout.speedTestCardCornerRadius, inset: 13) {
            VStack(spacing: 0) {
                gauge
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: 8)
                statsRow
                    .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gauge: some View {
        GeometryReader { geometry in
            let layout = min(geometry.size.width, geometry.size.height)
            let diameter = max(layout - 8, 0)
            ZStack {
                gaugeArc(diameter: diameter)
                GaugeScale(diameter: diameter, color: palette.secondaryText)
                gaugeButton(diameter: diameter)
            }
            .frame(width: layout, height: layout)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct GaugeMarkItem: Sendable {
        let text: String
        let cosRad: CGFloat
        let sinRad: CGFloat
        let extent: CGFloat
    }

    // 用同一套等宽数字字形绘制、测量刻度，避免三位数的外缘贴住弧线。
    private static let markFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)
    private static let anchorExtent: CGFloat = markRadialExtent("0", degrees: arcStart * 360 + 90)

    private static let scaleItems: [GaugeMarkItem] = {
        let marks = SpeedTestMath.gaugeMarks
        let steps = Double(marks.count - 1)
        return marks.enumerated().map { index, mark in
            let text = String(Int(mark))
            let fraction = Double(index) / steps
            let degrees = (arcStart + arcSpan * fraction) * 360 + 90
            let radians = degrees * .pi / 180
            return GaugeMarkItem(
                text: text,
                cosRad: cos(radians),
                sinRad: sin(radians),
                extent: markRadialExtent(text, degrees: degrees)
            )
        }
    }()

    /// 刻度数字放在进度弧内侧，文字保持正放。0 在左下起点，100 在右下终点。
    /// 以「0」的外缘为基准，较宽的数字往圆心收，避免右侧「100」贴到弧上。
    private struct GaugeScale: View {
        let diameter: CGFloat
        let color: Color

        var body: some View {
            let anchorRadius = diameter / 2 - arcLineWidth / 2 - 8
            let outerRadius = anchorRadius + anchorExtent
            ZStack {
                ForEach(scaleItems, id: \.text) { item in
                    let radius = outerRadius - item.extent
                    Text(item.text)
                        .font(Font(markFont))
                        .foregroundStyle(color)
                        .fixedSize()
                        .offset(x: item.cosRad * radius, y: item.sinRad * radius)
                }
            }
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }

    /// 文字外接矩形沿半径朝外伸出的距离。宽数字在左右两侧会伸得更远。
    private static func markRadialExtent(_ text: String, degrees: Double) -> CGFloat {
        let size = (text as NSString).size(withAttributes: [.font: markFont])
        let radians = degrees * .pi / 180
        return size.width / 2 * abs(cos(radians)) + size.height / 2 * abs(sin(radians))
    }

    private func gaugeArc(diameter: CGFloat) -> some View {
        let fraction = model.liveSpeed?.fraction ?? 0
        let color = model.phase == .upload ? palette.upload : palette.download
        func arc(_ fraction: Double, color: Color) -> some View {
            Circle()
                .trim(from: Self.arcStart, to: Self.arcStart + Self.arcSpan * fraction)
                .stroke(color, style: StrokeStyle(lineWidth: Self.arcLineWidth, lineCap: .round))
                .rotationEffect(.degrees(90))
        }
        return ZStack {
            arc(1, color: palette.separator)
            arc(fraction, color: color)
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }

    /// 只有这块圆钮响应悬浮和点击。
    private func gaugeButton(diameter: CGFloat) -> some View {
        let side = max(diameter - Self.innerCircleInset * 2, 0)
        return Button {
            model.toggle()
        } label: {
            ZStack {
                Circle()
                    .fill(palette.controlBackground)
                    .overlay {
                        if isGaugeHovering { Circle().fill(palette.primaryText.opacity(0.055)) }
                    }
                gaugeCenter
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isGaugeHovering = $0 }
        .accessibilityLabel(strings.speedTestTitle)
        .accessibilityValue(captionText)
    }

    private var gaugeCenter: some View {
        VStack(spacing: 1) {
            if model.phase == .latency && model.livePing == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 20, height: 20)
            } else {
                let hero = centerReading
                Text(hero.value)
                    .font(.system(size: hero.numeric ? 21 : 15, weight: .medium))
                    .foregroundStyle(hero.color)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                if let unit = hero.unit {
                    Text(unit)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(.horizontal, 14)
    }

    private var centerReading: (value: String, unit: String?, color: Color, numeric: Bool) {
        switch model.phase {
        case .latency:
            (SpeedTestMath.formatMilliseconds(model.livePing), strings.speedTestUnitMs, palette.primaryText, true)
        case .download, .upload:
            (model.liveSpeed?.rate.value ?? "…", model.liveSpeed?.rate.unit,
             model.phase == .upload ? palette.upload : palette.download, true)
        case .failed:
            (failureText, nil, palette.primaryText, false)
        case .idle, .finished:
            (strings.speedTestStart, nil, palette.primaryText, false)
        }
    }

    private var statsRow: some View {
        HStack(spacing: 0) {
            latencyCell(strings.speedTestPing, model.pingMilliseconds)
            latencyCell(strings.speedTestJitter, model.jitterMilliseconds)
            rateCell(strings.speedTestDownload, .download, model.downloadMegabits, palette.download)
            rateCell(strings.speedTestUpload, .upload, model.uploadMegabits, palette.upload)
        }
        .frame(height: 46)
    }

    private func latencyCell(_ title: String, _ milliseconds: Double?) -> some View {
        StatCell(label: title, palette: palette, valueColor: palette.primaryText) {
            (SpeedTestMath.formatMilliseconds(milliseconds), strings.speedTestUnitMs)
        }
    }

    private func rateCell(_ title: String, _ phase: SpeedTestPhase, _ result: Double?, _ color: Color) -> some View {
        let live = model.phase == phase
        let tint = live || model.phase == .finished ? color : palette.primaryText
        return StatCell(label: title, palette: palette, valueColor: tint) {
            live ? (model.liveSpeed?.rate ?? ("…", "MB/s")) : SpeedTestMath.formatByteRate(megabits: result)
        }
    }

    private struct StatCell: View {
        let label: String
        let palette: MonitorPalette
        let valueColor: Color
        let reading: () -> (String, String)

        var body: some View {
            let (value, unit) = reading()
            VStack(spacing: 2) {
                Text(label)
                    .font(MonitorTheme.labelFont)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(valueColor)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.system(size: 9.5))
                    .foregroundStyle(palette.tertiaryText)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var captionText: String {
        if isGaugeHovering, model.isRunning {
            return strings.speedTestTapToStop
        }
        switch model.phase {
        case .idle:
            return strings.speedTestHint
        case .latency:
            return strings.speedTestPhaseLatency
        case .download:
            return strings.speedTestPhaseDownload
        case .upload:
            return strings.speedTestPhaseUpload
        case .finished:
            return strings.speedTestPhaseDone
        case .failed:
            return failureText
        }
    }

    private var failureText: String {
        switch model.failureReason {
        case .offline:
            return strings.speedTestOffline
        case .timedOut:
            return strings.speedTestTimeout
        case .generic, .none:
            return strings.speedTestGenericError
        }
    }

    private static let arcStart = 0.12
    private static let arcSpan = 0.76
    private static let arcLineWidth: CGFloat = 5
    /// 中间圆钮相对表盘内收，给内侧刻度留出一圈空隙。
    private static let innerCircleInset: CGFloat = 28
}

private struct IdentityRow {
    let label: String
    let value: String
    var canReveal = false
}

#Preview("Speed Test") {
    let model = SpeedTestModel()
    model.applyPreviewFixture()
    return SpeedTestPanelView(language: .chs, colorScheme: .dark, model: model, onClose: {})
}
