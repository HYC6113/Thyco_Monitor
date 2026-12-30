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

    private var strings: MonitorStrings {
        MonitorStrings(language: language)
    }

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack(alignment: .topLeading) {
            panelChrome

            VStack(spacing: 0) {
                CompanionHeader(style: .game, strings: strings, onClose: onClose, onClear: engine.clearLocalSavedData) {
                    EmptyView()
                }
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
            engine.prepare()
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

        var last = ProcessInfo.processInfo.systemUptime
        frameTimerCancellable = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common)
            .autoconnect()
            .sink { [engine] _ in
                let now = ProcessInfo.processInfo.systemUptime
                engine.tick(delta: now - last)
                last = now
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

        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return GeometryReader { geometry in
            let circuit = TypeRacingCircuitTrack(size: geometry.size)
            ZStack {
                shape.fill(screenBG)
                Canvas { context, _ in TypeRacingPixelRenderer.drawCircuit(circuit, in: context) }
                TypeRacingCars(engine: engine, circuit: circuit, isDark: isDark)
                scanlineOverlay.clipShape(shape).allowsHitTesting(false)
            }
        }
        .padding(6)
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
            TypeRacingPixelRenderer.drawScanlines(context: context, size: size, opacity: 0.5)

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

private struct TypeRacingCars: View {
    let engine: TypeRacingGameEngine
    let circuit: TypeRacingCircuitTrack
    let isDark: Bool

    var body: some View {
        let runner = engine.runnerTrackPhase
        let chaser = engine.chaserTrackPhase
        Canvas { context, _ in
            TypeRacingPixelRenderer.drawCars(circuit, in: context, runner: runner, chaser: chaser, isDark: isDark)
        }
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
            TypeRacingPixelRenderer.drawScanlines(context: context, size: size, opacity: 0.45)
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
        TypeRacingGlyphStripView(glyphs: engine.visibleGlyphItems(), isDark: isDark, wrongFlash: engine.wrongFlash)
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

private struct TypeRacingGlyphStripView: View, Equatable {
    let glyphs: TypeRacingGlyphs
    let isDark: Bool
    let wrongFlash: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(glyphs) { item in
                let style = glyphStyle(item.state)
                Text(String(item.character))
                    .font(TypeRacingPixelStyle.font(size: 22))
                    .foregroundStyle(style.text)
                    .shadow(color: style.glow, radius: style.radius)
                    .shadow(color: style.glow.opacity(0.5), radius: style.radius * 2)
                    .position(x: item.baseX.rounded(.down), y: TypeRacingGameEngine.laneHeight / 2)
            }
        }
        .frame(
            width: TypeRacingWindowLayout.typingLaneWidth,
            height: TypeRacingGameEngine.laneHeight,
            alignment: .topLeading
        )
    }

    private func glyphStyle(_ state: TypeRacingCharState) -> (text: Color, glow: Color, radius: CGFloat) {
        typealias Pixel = TypeRacingPixelStyle
        switch state {
        case .typed: return (Pixel.doneText(isDark: isDark), .clear, 0)
        case .pending: return (Pixel.pendingText(isDark: isDark), Pixel.screenGlow.opacity(0.35), 1.5)
        case .current where wrongFlash: return (Pixel.danger, Pixel.danger.opacity(0.7), 3)
        case .current: return (Pixel.textCurrent, Pixel.screenGlow.opacity(0.85), 3)
        }
    }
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
