import AppKit
import Combine
import SwiftUI

struct TypeRacingGameView: View {
    let language: AppLanguage
    let colorScheme: ColorScheme
    let onClose: () -> Void

    @State private var engine = TypeRacingGameEngine()
    /// 仅在 `.playing` 阶段订阅，避免待开始/结束时仍以 60Hz 唤醒 SwiftUI。
    @State private var frameTimerCancellable: AnyCancellable?
    @State private var frameClock = FrameClock()

    private var strings: MonitorStrings {
        MonitorStrings(language: language)
    }

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack(alignment: .topLeading) {
            panelChrome

            VStack(spacing: 0) {
                TypeRacingHeaderView(
                    strings: strings,
                    onClose: onClose,
                    onClearSavedData: { engine.clearLocalSavedData() }
                )
                TypeRacingPlaygroundView(engine: engine, isDark: isDark, strings: strings)
                    .padding(.horizontal, TypeRacingWindowLayout.outerPadding)
                    .padding(.bottom, TypeRacingWindowLayout.outerPadding)
            }
        }
        .frame(
            width: TypeRacingWindowLayout.width,
            height: TypeRacingWindowLayout.contentHeight
        )
        .clipShape(
            RoundedRectangle(
                cornerRadius: TypeRacingWindowLayout.panelCornerRadius,
                style: .continuous
            )
        )
        .overlay {
            TypeRacingKeyCaptureView(onInput: handleKeyInput)
                .frame(
                    width: TypeRacingWindowLayout.width,
                    height: TypeRacingWindowLayout.contentHeight
                        - TypeRacingWindowLayout.panelHeaderHeight
                )
                .offset(y: TypeRacingWindowLayout.panelHeaderHeight)
        }
        .onAppear {
            engine.prepare(language: language)
            frameClock.last = Date()
            syncFrameTimer(for: engine.phase)
        }
        .onChange(of: engine.phase) { _, phase in
            syncFrameTimer(for: phase)
        }
        .onDisappear {
            frameTimerCancellable?.cancel()
            frameTimerCancellable = nil
            engine.teardown()
        }
        .preferredColorScheme(colorScheme)
    }

    private func syncFrameTimer(for phase: TypeRacingPhase) {
        frameTimerCancellable?.cancel()
        frameTimerCancellable = nil
        guard phase == .playing else { return }

        frameClock.last = Date()
        frameTimerCancellable = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common)
            .autoconnect()
            .sink { now in
                let last = frameClock.last
                frameClock.last = now
                engine.tick(delta: now.timeIntervalSince(last))
            }
    }

    // MARK: - 浮动面板外观

    private var panelChrome: some View {
        RoundedRectangle(cornerRadius: TypeRacingWindowLayout.panelCornerRadius, style: .continuous)
            .fill(isDark ? TypeRacingPixelStyle.terminalBGDark : TypeRacingPixelStyle.terminalBG)
            .overlay(
                RoundedRectangle(cornerRadius: TypeRacingWindowLayout.panelCornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                TypeRacingPixelStyle.screenGlowSoft.opacity(isDark ? 0.35 : 0.28),
                                Color.white.opacity(isDark ? 0.06 : 0.14)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }

    private func handleKeyInput(_ text: String) {
        if text == "\u{1B}" {
            onClose()
            return
        }
        engine.handleInput(text)
    }
}

// MARK: - Header

private struct TypeRacingHeaderView: View {
    let strings: MonitorStrings
    let onClose: () -> Void
    let onClearSavedData: () -> Void

    @State private var isEscCapsuleHovering = false
    @State private var isClearDataHovering = false

    private static let headerCapsuleHeight: CGFloat = 20
    private static let headerCapsuleStroke: CGFloat = 0.5

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            exitHintBar
            PanelWindowDragArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            clearSavedDataControl
        }
        .padding(.top, TypeRacingWindowLayout.panelHeaderTopInset)
        .padding(.horizontal, 14)
        .frame(height: TypeRacingWindowLayout.panelHeaderHeight, alignment: .top)
        .frame(maxWidth: .infinity)
    }

    private var exitHintBar: some View {
        HStack(spacing: 4) {
            escExitCapsule
            Text(strings.typeRacingExitSuffix)
                .font(TypeRacingPixelStyle.font(size: 10))
                .foregroundStyle(TypeRacingPixelStyle.screenGlowSoft.opacity(0.75))
        }
    }

    private var escExitCapsule: some View {
        Button(action: onClose) {
            Text(strings.cleanModeExitKey)
                .font(TypeRacingPixelStyle.font(size: 11))
                .foregroundStyle(
                    TypeRacingPixelStyle.screenGlowSoft.opacity(isEscCapsuleHovering ? 1 : 0.9)
                )
                .frame(height: Self.headerCapsuleHeight)
                .padding(.horizontal, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(TypeRacingPixelStyle.screenGlowSoft.opacity(isEscCapsuleHovering ? 0.18 : 0.1))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            TypeRacingPixelStyle.screenGlowSoft.opacity(isEscCapsuleHovering ? 0.55 : 0.4),
                            lineWidth: Self.headerCapsuleStroke
                        )
                )
        }
        .buttonStyle(.plain)
        .frame(height: Self.headerCapsuleHeight)
        .contentShape(Capsule())
        .onHover { isEscCapsuleHovering = $0 }
    }

    private var clearSavedDataControl: some View {
        HStack(spacing: 6) {
            if isClearDataHovering {
                Text(strings.typeRacingClearSavedData)
                    .font(TypeRacingPixelStyle.font(size: 10))
                    .foregroundStyle(TypeRacingPixelStyle.screenGlowSoft.opacity(0.82))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity)
            }
            clearSavedDataCapsule
        }
        .animation(.easeOut(duration: 0.15), value: isClearDataHovering)
        .onHover { isClearDataHovering = $0 }
    }

    private var clearSavedDataCapsule: some View {
        Button(action: onClearSavedData) {
            Image(systemName: CompanionPanelSymbols.clearData)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    clearDataIconPrimary,
                    clearDataIconSecondary
                )
                .imageScale(.medium)
                .frame(width: 28, height: Self.headerCapsuleHeight)
                .background(
                    Capsule(style: .continuous)
                        .fill(TypeRacingPixelStyle.screenGlowSoft.opacity(isClearDataHovering ? 0.16 : 0.09))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            TypeRacingPixelStyle.screenGlowSoft.opacity(isClearDataHovering ? 0.48 : 0.34),
                            lineWidth: Self.headerCapsuleStroke
                        )
                )
        }
        .buttonStyle(.plain)
        .frame(height: Self.headerCapsuleHeight)
        .contentShape(Capsule())
        .accessibilityLabel(strings.typeRacingClearSavedData)
    }

    private var clearDataIconPrimary: Color {
        TypeRacingPixelStyle.screenGlowSoft.opacity(isClearDataHovering ? 0.95 : 0.82)
    }

    private var clearDataIconSecondary: Color {
        TypeRacingPixelStyle.screenGlowSoft.opacity(isClearDataHovering ? 0.55 : 0.42)
    }
}

// MARK: - Observation-scoped content

/// 静态外框只依赖主题；高频变化的赛道、HUD 和打字带各自读取自己的状态。
private struct TypeRacingPlaygroundView: View {
    let engine: TypeRacingGameEngine
    let isDark: Bool
    let strings: MonitorStrings

    var body: some View {
        VStack(spacing: 0) {
            TypeRacingStageView(engine: engine, isDark: isDark, strings: strings)
            TypeRacingTypingLaneView(engine: engine, isDark: isDark)
        }
        .clipShape(gameContentBottomShape)
        .overlay(
            gameContentBottomShape
                .strokeBorder(Color.black.opacity(0.5), lineWidth: 2)
        )
    }

    private var gameContentBottomShape: UnevenRoundedRectangle {
        let radius = TypeRacingWindowLayout.contentBottomCornerRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius,
            topTrailingRadius: 0,
            style: .continuous
        )
    }
}

private struct TypeRacingStageView: View {
    let engine: TypeRacingGameEngine
    let isDark: Bool
    let strings: MonitorStrings

    private var showsStageMessage: Bool {
        engine.phase == .ready || engine.phase == .caught
    }

    var body: some View {
        let bezel = isDark ? TypeRacingPixelStyle.bezelDark : TypeRacingPixelStyle.bezel

        return ZStack {
            Rectangle()
                .fill(bezel)

            idleStageSnapshot {
                gameStagePlayfield

                if showsStageMessage {
                    // 用静态遮罩替代实时 blur，避免拖动窗口时每帧重算高斯模糊。
                    Color.black.opacity(0.42)
                        .allowsHitTesting(false)
                }

                TypeRacingDistanceHUD(engine: engine, strings: strings)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 10)
                    .padding(.trailing, 12)

                if engine.phase == .ready {
                    stageMessageOverlay { readyOverlay }
                }

                if engine.phase == .caught {
                    stageMessageOverlay { caughtOverlay }
                }
            }
        }
        .frame(height: TypeRacingWindowLayout.sceneHeight)
    }

    /// 非进行中的阶段画面静止，栅格化后拖动窗口只需平移位图。
    @ViewBuilder
    private func idleStageSnapshot<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if engine.phase == .playing {
            content()
        } else {
            content()
                .drawingGroup(opaque: false, colorMode: .nonLinear)
        }
    }

    private var gameStagePlayfield: some View {
        let screenBG = isDark ? TypeRacingPixelStyle.screenBGDark : TypeRacingPixelStyle.screenBG

        return ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(screenBG)
                .padding(6)

            TypeRacingCircuitView(engine: engine, isDark: isDark)
                .padding(6)

            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.clear)
                .overlay { scanlineOverlay }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(6)
                .allowsHitTesting(false)
        }
        .drawingGroup()
    }

    private var scanlineOverlay: some View {
        Canvas { context, size in
            // 中心磷光晕染：屏幕中心更亮，营造发光感
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let bloom = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            context.fill(
                Path(bloom),
                with: .radialGradient(
                    Gradient(colors: [
                        TypeRacingPixelStyle.screenGlow.opacity(0.10),
                        .clear
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.6
                )
            )

            // 扫描线：逐行压暗，复古 CRT 行栅
            let step: CGFloat = 3
            var y: CGFloat = 0
            while y < size.height {
                let line = CGRect(x: 0, y: y, width: size.width, height: 1.4)
                context.fill(Path(line), with: .color(TypeRacingPixelStyle.scanline.opacity(0.5)))
                y += step
            }

            // 暗角（晕影）：四周压暗，模拟显像管玻璃边缘
            context.fill(
                Path(bloom),
                with: .radialGradient(
                    Gradient(colors: [
                        .clear,
                        .black.opacity(0.45)
                    ]),
                    center: center,
                    startRadius: min(size.width, size.height) * 0.32,
                    endRadius: max(size.width, size.height) * 0.72
                )
            )

            // 边框内发光
            let glow = bloom.insetBy(dx: 1, dy: 1)
            context.stroke(
                Path(roundedRect: glow, cornerRadius: 5),
                with: .color(TypeRacingPixelStyle.screenGlow.opacity(0.28)),
                lineWidth: 1.5
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stageMessageOverlay<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.28)
            content()
                .multilineTextAlignment(.center)
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .background {
                    let shape = RoundedRectangle(
                        cornerRadius: TypeRacingWindowLayout.messageCardCornerRadius,
                        style: .continuous
                    )
                    shape.fill(Color.black.opacity(0.78))
                        .overlay {
                            shape.fill(
                                RadialGradient(
                                    colors: [
                                        TypeRacingPixelStyle.screenGlow.opacity(0.08),
                                        .clear
                                    ],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: 120
                                )
                            )
                        }
                }
                .overlay {
                    RoundedRectangle(
                        cornerRadius: TypeRacingWindowLayout.messageCardCornerRadius,
                        style: .continuous
                    )
                    .strokeBorder(
                        TypeRacingPixelStyle.screenGlowSoft.opacity(0.6),
                        lineWidth: 1
                    )
                }
                .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(6)
    }

    private var readyOverlay: some View {
        VStack(spacing: 6) {
            Text(strings.typeRacingReadyTitle)
                .font(TypeRacingPixelStyle.font(size: 13))
                .foregroundStyle(TypeRacingPixelStyle.hudText)
            Text(strings.typeRacingReadyHint)
                .font(TypeRacingPixelStyle.font(size: 10))
                .foregroundStyle(TypeRacingPixelStyle.screenGlowSoft)
        }
    }

    private var caughtOverlay: some View {
        VStack(spacing: 6) {
            Text(strings.typeRacingCaughtTitle)
                .font(TypeRacingPixelStyle.font(size: 13))
                .foregroundStyle(TypeRacingPixelStyle.danger)
            Text(strings.typeRacingCaughtHint)
                .font(TypeRacingPixelStyle.font(size: 10))
                .foregroundStyle(TypeRacingPixelStyle.screenGlowSoft)
            if engine.bestDistanceMeters > 0 {
                Text(strings.typeRacingBest(engine.bestDistanceMeters))
                    .font(TypeRacingPixelStyle.font(size: 11))
                    .foregroundStyle(TypeRacingPixelStyle.hudText)
                    .shadow(color: TypeRacingPixelStyle.screenGlow.opacity(0.4), radius: 2)
                    .padding(.top, 2)
            }
        }
    }
}

private struct TypeRacingCircuitView: View {
    let engine: TypeRacingGameEngine
    let isDark: Bool

    var body: some View {
        let runnerPhase = engine.runnerTrackPhase
        let chaserPhase = engine.chaserTrackPhase
        Canvas { context, size in
            TypeRacingPixelRenderer.drawCircuit(
                context: context,
                size: size,
                runnerPhase: runnerPhase,
                chaserPhase: chaserPhase,
                runnerColor: TypeRacingPixelStyle.runnerColor(isDark: isDark),
                chaserColor: TypeRacingPixelStyle.chaserColor(isDark: isDark)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TypeRacingDistanceHUD: View {
    let engine: TypeRacingGameEngine
    let strings: MonitorStrings

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(strings.typeRacingDistance)
                .font(TypeRacingPixelStyle.font(size: 10))
                .foregroundStyle(TypeRacingPixelStyle.hudText.opacity(0.75))
            Text("\(engine.distanceMeters) m")
                .font(TypeRacingPixelStyle.font(size: 18))
                .foregroundStyle(TypeRacingPixelStyle.hudText)
                .monospacedDigit()
        }
        .shadow(color: TypeRacingPixelStyle.screenGlow.opacity(0.28), radius: 3, x: 0, y: 0)
    }
}

private struct TypeRacingTypingLaneView: View {
    let engine: TypeRacingGameEngine
    let isDark: Bool

    var body: some View {
        let laneWidth = TypeRacingWindowLayout.typingLaneWidth
        let laneBG = isDark ? TypeRacingPixelStyle.screenBGDark : TypeRacingPixelStyle.screenBG

        return Group {
            if engine.phase == .playing {
                laneContent(laneWidth: laneWidth, laneBG: laneBG)
            } else {
                laneContent(laneWidth: laneWidth, laneBG: laneBG)
                    .drawingGroup(opaque: false, colorMode: .nonLinear)
            }
        }
        .frame(width: laneWidth, height: TypeRacingGameEngine.laneHeight)
        .frame(maxWidth: .infinity)
        .frame(height: TypeRacingWindowLayout.typingHeight, alignment: .center)
    }

    private func laneContent(laneWidth: CGFloat, laneBG: Color) -> some View {
        ZStack(alignment: .leading) {
            Color.clear
                .onAppear { engine.configureLaneWidth(laneWidth) }

            Rectangle()
                .fill(laneBG)
                .overlay {
                    laneScanlineOverlay
                        .allowsHitTesting(false)
                }

            TypeRacingTypingTrackView(engine: engine, isDark: isDark)
                .frame(width: laneWidth, height: TypeRacingGameEngine.laneHeight)

            Rectangle()
                .fill(TypeRacingPixelStyle.danger)
                .frame(width: 3)
                .shadow(color: TypeRacingPixelStyle.danger.opacity(0.8), radius: 4)
                .offset(x: TypeRacingGameEngine.catchLineX - 1)
                .zIndex(1)
                .allowsHitTesting(false)
        }
    }

    private var laneScanlineOverlay: some View {
        Canvas { context, size in
            let step: CGFloat = 3
            var y: CGFloat = 0
            while y < size.height {
                let line = CGRect(x: 0, y: y, width: size.width, height: 1.4)
                context.fill(Path(line), with: .color(TypeRacingPixelStyle.scanline.opacity(0.45)))
                y += step
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 每帧只更新偏移；字形本身通过 `Equatable` 复用，只有可见范围、已打状态或错误闪烁改变时才重建。
private struct TypeRacingTypingTrackView: View {
    let engine: TypeRacingGameEngine
    let isDark: Bool

    var body: some View {
        let offset = engine.streamOffset
        // 等价于旧实现逐字形 floor(baseX - streamOffset)：floor(baseX - s) = floor(baseX) - ceil(s - frac(baseX))。
        let pixelOffset = (offset - engine.streamBaseFraction).rounded(.up)
        let glyphs = engine.visibleGlyphItems().map { item in
            RenderedGlyph(
                id: item.index,
                character: item.character,
                state: item.state,
                x: item.baseX.rounded(.down)
            )
        }
        TypeRacingGlyphStripView(glyphs: glyphs, isDark: isDark, wrongFlash: engine.wrongFlash)
            .equatable()
            .offset(x: -pixelOffset)
            .frame(
                width: TypeRacingWindowLayout.typingLaneWidth,
                height: TypeRacingGameEngine.laneHeight,
                alignment: .topLeading
            )
            .clipped()
    }
}

private struct RenderedGlyph: Identifiable, Equatable {
    let id: Int
    let character: Character
    let state: TypeRacingCharState
    let x: CGFloat
}

private struct TypeRacingGlyphStripView: View, Equatable {
    let glyphs: [RenderedGlyph]
    let isDark: Bool
    let wrongFlash: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(glyphs) { item in
                Text(String(item.character))
                    .font(TypeRacingPixelStyle.font(size: 22))
                    .foregroundStyle(color(for: item.state))
                    .shadow(color: glowColor(for: item.state), radius: glowRadius(for: item.state))
                    .shadow(color: glowColor(for: item.state).opacity(0.5), radius: glowRadius(for: item.state) * 2)
                    .position(x: item.x, y: TypeRacingGameEngine.laneHeight / 2)
            }
        }
        .frame(
            width: TypeRacingWindowLayout.typingLaneWidth,
            height: TypeRacingGameEngine.laneHeight,
            alignment: .topLeading
        )
    }

    private func color(for state: TypeRacingCharState) -> Color {
        switch state {
        case .typed:
            return TypeRacingPixelStyle.doneText(isDark: isDark)
        case .pending:
            return TypeRacingPixelStyle.pendingText(isDark: isDark)
        case .current:
            if wrongFlash {
                return TypeRacingPixelStyle.danger
            }
            return TypeRacingPixelStyle.textCurrent
        }
    }

    private func glowColor(for state: TypeRacingCharState) -> Color {
        switch state {
        case .typed:
            return .clear
        case .pending:
            return TypeRacingPixelStyle.screenGlow.opacity(0.35)
        case .current:
            return wrongFlash
                ? TypeRacingPixelStyle.danger.opacity(0.7)
                : TypeRacingPixelStyle.screenGlow.opacity(0.85)
        }
    }

    private func glowRadius(for state: TypeRacingCharState) -> CGFloat {
        switch state {
        case .typed: return 0
        case .pending: return 1.5
        case .current: return 3
        }
    }
}

// MARK: - 帧计时容器

/// 引用类型的帧计时基准：更新其属性不会触发 SwiftUI 视图失效。
private final class FrameClock {
    var last = Date()
}

// MARK: - Key capture

private struct TypeRacingKeyCaptureView: NSViewRepresentable {
    let onInput: (String) -> Void

    func makeNSView(context: Context) -> TypeRacingKeyCaptureNSView {
        let view = TypeRacingKeyCaptureNSView()
        view.onInput = onInput
        return view
    }

    func updateNSView(_ nsView: TypeRacingKeyCaptureNSView, context: Context) {
        nsView.onInput = onInput
    }
}

private final class TypeRacingKeyCaptureNSView: NSView {
    var onInput: ((String) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onInput?("\u{1B}")
            return
        }

        if event.isARepeat { return }

        if TypeRacingKeyInput.isShortcutEvent(event) {
            super.keyDown(with: event)
            return
        }

        if let mapped = TypeRacingKeyInput.normalizedGameCharacter(from: event) {
            onInput?(String(mapped))
            return
        }

        if let chars = event.characters, chars.count == 1, let ch = chars.first,
           let normalized = TypeRacingTextFactory.normalizedInput(ch),
           TypeRacingTextFactory.isTypingCharacter(normalized) {
            onInput?(String(normalized))
            return
        }

        // 方向键、功能键，以及游戏字符集之外的符号：就地吞掉。
        // super.keyDown 会沿响应链走到 NSWindow.noResponder，从而播放系统提示音。
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

#Preview("Type Racing") {
    TypeRacingGameView(language: .eng, colorScheme: .light, onClose: {})
        .frame(
            width: TypeRacingWindowLayout.width,
            height: TypeRacingWindowLayout.contentHeight
        )
}
