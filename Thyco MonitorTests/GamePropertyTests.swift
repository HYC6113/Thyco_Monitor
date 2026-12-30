import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：打字流字符集、可见字符/压缩不变量、字形像素对齐与伴生面板布局。
@MainActor
@Suite(.serialized)
struct GamePropertyTests {
    @Test func circuitKeepsOriginalPositionsAcrossLaps() {
        let circuit = TypeRacingCircuitTrack(size: CGSize(width: 560, height: 206))
        // 旧版 140 点路线在起点、凹口及两侧直道的坐标，允许 CoreGraphics 的单精度取整差异。
        let points: [(CGFloat, CGFloat, CGFloat)] = [
            (0, 12, 24.74), (0.125, 148.8, 46.124966), (0.25, 287.821188, 84.8),
            (0.5, 468, 120.402182), (0.725, 226.547103, 194)
        ]
        for (phase, x, y) in points {
            for lap in [-1, 0, 1] {
                let point = circuit.point(at: phase + CGFloat(lap))
                #expect(hypot(point.x - x, point.y - y) < 0.001)
            }
        }
    }

    @Test func glyphSnapshotsShareOnlyEquivalentVisibleContent() throws {
        let engine = TypeRacingGameEngine()
        engine.configureLaneWidth(564)
        engine.restart()
        let initial = engine.visibleGlyphItems()
        let first = try #require(initial.first)
        engine.tick(delta: 1 / 60.0)
        #expect(initial == engine.visibleGlyphItems())
        engine.handleInput(String(first.character))
        #expect(initial != engine.visibleGlyphItems())
        #expect(initial.first?.state == .current)
        #expect(engine.visibleGlyphItems().first?.state == .typed)
        engine.configureLaneWidth(570)
        #expect(initial.first?.baseX != engine.visibleGlyphItems().first?.baseX)
    }

    @Test func generatedStreamsContainOnlyTypingCharacters() {
        let seed = propertySeed(0x57EA)
        let count = propertyCaseCount(0x57EA)
        var rng = SeededGenerator(seed: seed)
        let allowed = Set(TypeRacingTextFactory.charset)

        for iteration in 0..<count {
            let initial = TypeRacingTextFactory.initialStream()
            #expect(initial.count >= 140, "seed=\(seed) iteration=\(iteration)")
            #expect(initial.allSatisfy { $0 != " " && allowed.contains($0) }, "seed=\(seed) iteration=\(iteration)")
            let chunk = TypeRacingTextFactory.appendChunk()
            #expect((4...11).contains(chunk.count), "seed=\(seed) iteration=\(iteration)")
            #expect(chunk.allSatisfy { allowed.contains($0) }, "seed=\(seed) iteration=\(iteration)")
            #expect(Set(chunk).isSubset(of: allowed), "seed=\(seed) iteration=\(iteration)")
            _ = rng.next()
        }
    }

    @Test func normalizedInputIsIdempotentAndTypingPredicateAgrees() {
        let seed = propertySeed(0x70E5)
        let count = propertyCaseCount(0x70E5)
        var rng = SeededGenerator(seed: seed)
        let allowed = Set(TypeRacingTextFactory.charset)
        let specials: [Character] = [
            "a", "Z", "7", "!", "\"", "\\", " ", "　", "\n", "\r",
            "。", "｡", "“", "”", "‘", "’", "Ａ", "ａ", "７", "！",
            "；", "，", "．", "；", "é", "中", "👨‍👩‍👧", "\t"
        ]

        for iteration in 0..<count {
            let character: Character = if rng.chance(0.75) {
                rng.element(of: specials)
            } else {
                if let scalar = Unicode.Scalar(UInt32(rng.int(in: 32...0x2FFF))) {
                    Character(String(scalar))
                } else {
                    "a"
                }
            }
            let normalized = TypeRacingTextFactory.normalizedInput(character)
            let expectedTyping = normalized.map { allowed.contains($0) } ?? false
            #expect(
                TypeRacingTextFactory.isTypingCharacter(character) == expectedTyping,
                "seed=\(seed) iteration=\(iteration) character=\(character.debugDescription)"
            )
            if let normalized {
                #expect(
                    TypeRacingTextFactory.normalizedInput(normalized) == normalized,
                    "seed=\(seed) iteration=\(iteration) character=\(character.debugDescription)"
                )
                #expect(
                    TypeRacingTextFactory.isTypingCharacter(normalized) == allowed.contains(normalized),
                    "seed=\(seed) iteration=\(iteration) character=\(character.debugDescription)"
                )
            }
        }
    }

    @Test func physicalKeyMappingOnlyProducesTypingCharactersOrSpace() {
        for keyCode in UInt16(0)...UInt16(0x7F) {
            for shift in [false, true] {
                for capsLock in [false, true] {
                    for command in [false, true] {
                        for control in [false, true] {
                            let event = keyEvent(
                                keyCode,
                                shift: shift,
                                capsLock: capsLock,
                                command: command,
                                control: control
                            )
                            #expect(
                                TypeRacingKeyInput.isShortcutEvent(event) == (command || control),
                                "keyCode=\(keyCode) command=\(command) control=\(control)"
                            )
                            if let character = TypeRacingKeyInput.character(from: event) {
                                #expect(
                                    character == " " || TypeRacingTextFactory.isTypingCharacter(character),
                                    "keyCode=\(keyCode) shift=\(shift) capsLock=\(capsLock) character=\(character.debugDescription)"
                                )
                            }
                            if let normalized = TypeRacingKeyInput.normalizedGameCharacter(from: event) {
                                #expect(
                                    normalized == " " || TypeRacingTextFactory.isTypingCharacter(normalized),
                                    "keyCode=\(keyCode) normalized=\(normalized.debugDescription)"
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func distanceDependsOnPlayingTimeAndCorrectKeysInsteadOfFrameCount() {
        for fps in [30, 60, 120] {
            let engine = TypeRacingGameEngine()
            engine.handleInput(" ")
            engine.handleInput(String(engine.streamText[0]))
            for _ in 0..<(fps * 10) {
                engine.tick(delta: 1.0 / Double(fps))
            }
            engine.tick(delta: 2) // 唤醒后忽略过长的停顿
            #expect(engine.phase == .playing)
            #expect(engine.distanceMeters == 602, "fps=\(fps)")
            engine.restart()
            #expect(engine.distanceMeters == 0)
        }
    }

    @Test func scoreIsInvariantUnderFrameSplittingPausesAndMistakes() async throws {
        let seed = propertySeed(0x5C0AE)
        var rng = SeededGenerator(seed: seed)
        // 1/1024 秒可以被 Double 精确表示。两次游戏的总时长与正确按键数相同，分帧和错字不同。
        let engine = TypeRacingGameEngine()
        defer { engine.teardown() }
        for iteration in 0..<propertyCaseCount(0x5C0AE) {
            if iteration.isMultiple(of: 32) { await Task.yield() }
            let total = rng.int(in: 1...8192)
            let keys = rng.int(in: 0...64)
            let expected = (60 * total + 512) / 1024 + 2 * keys
            for split in [false, true] {
                engine.restart()
                try #require(!engine.wrongFlash && engine.distanceMeters == 0)
                let correct = engine.streamText.prefix(keys)
                if split {
                    let wrong = engine.streamText[0] == "A" ? "B" : "A"
                    engine.handleInput(wrong)
                    try #require(engine.wrongFlash && engine.streamIndex == 0)
                }
                engine.handleInput(String(correct))
                var remaining = total
                while remaining > 0 {
                    let ticks = min(remaining, split ? rng.int(in: 1...128) : 511)
                    if split { engine.tick(delta: rng.element(of: [-1, 0, 0.5, 4, .nan, .infinity])) }
                    engine.tick(delta: Double(ticks) / 1024)
                    remaining -= ticks
                }
                try #require(engine.phase == .playing && engine.distanceMeters == expected,
                             "seed=\(seed) iteration=\(iteration) ticks=\(total) keys=\(keys) split=\(split)")
            }
        }
    }

    @Test func wrongKeysOnlyTriggerFlashWithoutChangingMotion() throws {
        let clean = TypeRacingGameEngine()
        let mistakes = TypeRacingGameEngine()
        clean.restart()
        mistakes.restart()
        defer { mistakes.teardown() }
        let wrong = mistakes.streamText[0] == "A" ? "B" : "A"
        for frame in 0..<240 {
            if frame.isMultiple(of: 12) { mistakes.handleInput(wrong) }
            clean.tick(delta: 1 / 60)
            mistakes.tick(delta: 1 / 60)
            try #require(mistakes.wrongFlash && mistakes.streamIndex == 0)
            try #require(mistakes.streamOffset == clean.streamOffset && mistakes.roadTravel == clean.roadTravel)
            try #require(mistakes.distanceMeters == clean.distanceMeters)
        }
        mistakes.restart()
        #expect(!mistakes.wrongFlash)
    }

    @Test func halfMeterTiesRoundTheSameAtDifferentRefreshRates() throws {
        // 奇数个 1/8 秒对应精确的半米边界。不能因为分帧的累计误差丢掉一米。
        for fps in [24, 40, 120, 144, 240] {
            let engine = TypeRacingGameEngine()
            engine.restart()
            for eighth in 1...64 {
                for _ in 0..<(fps / 8) { engine.tick(delta: 1 / Double(fps)) }
                try #require(engine.distanceMeters == (15 * eighth + 1) / 2, "fps=\(fps) eighth=\(eighth)")
            }
        }
    }

    @Test func visibleRangeMatchesStrictEdgesAtAdjacentRepresentableWidths() throws {
        let engine = TypeRacingGameEngine()
        engine.restart()
        let width = TypeRacingGameEngine.charWidth
        for frame in 0...30 {
            if frame > 0 { engine.tick(delta: 1 / 60) }
            // 由右侧开区间边界反推轨道宽度，再用实际绘制顺序逐字判断。
            for index in 11...20 {
                let exact = (CGFloat(index - 2) * width - engine.streamOffset) / 0.32
                for lane in [exact.nextDown, exact, exact.nextUp] {
                    engine.configureLaneWidth(lane)
                    let x = lane * 0.68 + CGFloat(index) * width - engine.streamOffset
                    let drawn = engine.visibleGlyphItems().indices.contains(index)
                    try #require(drawn == (x < lane + 2 * width), "frame=\(frame) lane=\(lane) index=\(index) x=\(x)")
                }
            }
        }
    }

    @Test func leftEdgeExcludesFullyScrolledGlyphsAtAdjacentRepresentableWidths() throws {
        let engine = TypeRacingGameEngine()
        engine.restart()
        engine.handleInput(String(engine.streamText.prefix(64)))
        let width = TypeRacingGameEngine.charWidth
        for _ in 0..<30 { engine.tick(delta: 0.4) }
        for index in 0...7 {
            let exact = (engine.streamOffset - CGFloat(index + 1) * width) / 0.68
            for lane in [exact.nextDown, exact, exact.nextUp] {
                engine.configureLaneWidth(lane)
                let x = lane * 0.68 + CGFloat(index) * width - engine.streamOffset
                let drawn = engine.visibleGlyphItems().indices.contains(index)
                try #require(drawn == (x > -width), "lane=\(lane) index=\(index) x=\(x)")
            }
        }
    }

    @Test func visibleCharactersCoverExactlyTheOnscreenStreamInEveryState() async {
        let seed = propertySeed(0x715B1E)
        let count = propertyCaseCount(0x715B1E)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<count {
            // 每组最多模拟 1200 帧，组间释放主线程给同一宿主的窗口动画和计时器。
            await Task.yield()
            let engine = TypeRacingGameEngine()
            engine.prepare()
            let inputWidth = CGFloat(rng.int(in: 320...700))
            engine.configureLaneWidth(inputWidth)
            engine.handleInput(" ")
            #expect(engine.phase == .playing, "seed=\(seed) iteration=\(iteration)")

            let laneWidth = max(CGFloat(320), inputWidth)
            let streamStartX = laneWidth * 0.68
            let frames = rng.int(in: 60...1_200)

            for frame in 0..<frames {
                if frame.isMultiple(of: 2), engine.phase == .playing, engine.streamIndex < engine.streamText.count {
                    engine.handleInput(String(engine.streamText[engine.streamIndex]))
                }
                engine.tick(delta: rng.double(in: 0.001...0.04))
                if frame.isMultiple(of: 25) || frame == frames - 1 {
                    assertVisibleInvariants(
                        engine: engine,
                        laneWidth: laneWidth,
                        streamStartX: streamStartX,
                        context: "seed=\(seed) iteration=\(iteration) frame=\(frame)"
                    )
                }
            }
        }
    }

    @Test func compactionPreservesVisibleGeometryAndKeepsStreamBounded() {
        let seeds: [UInt64] = [0xC0B1, 0xC0B2, 0xC0B3, 0xC0B4]
        for (caseIndex, seed) in seeds.enumerated() {
            let engine = TypeRacingGameEngine()
            engine.prepare()
            let inputWidth: CGFloat = 500
            engine.configureLaneWidth(inputWidth)
            engine.handleInput(" ")

            // 先把已打字符推过 maxConsumedBacklog，再模拟足够长的滚动；压缩必须发生在追上前。
            while engine.streamIndex < 600 {
                guard engine.streamIndex < engine.streamText.count else {
                    Issue.record("stream unexpectedly exhausted in compaction case \(caseIndex)")
                    break
                }
                engine.handleInput(String(engine.streamText[engine.streamIndex]))
            }
            let countBefore = engine.streamText.count
            let indexBefore = engine.streamIndex
            var compacted = false
            for _ in 0..<600 {
                engine.tick(delta: 0.4)
                assertVisibleInvariants(
                    engine: engine,
                    laneWidth: inputWidth,
                    streamStartX: inputWidth * 0.68,
                    context: "compaction seed=\(seed)"
                )
                if engine.streamIndex < indexBefore {
                    compacted = true
                    break
                }
            }
            #expect(compacted, "compaction case \(caseIndex) seed=\(seed)")
            #expect(engine.streamText.count < countBefore, "compaction case \(caseIndex) seed=\(seed)")
        }
    }

    @Test func companionFrameFollowsSidePreferenceAndNeverOverlapsWhenRoomExists() {
        let seed = propertySeed(0x1A70)
        let count = propertyCaseCount(0x1A70)
        var rng = SeededGenerator(seed: seed)
        let size = TypeRacingWindowLayout.contentSize
        let gap = TypeRacingWindowLayout.gapBesideMonitorPanel
        let margin: CGFloat = 8

        for iteration in 0..<count {
            let screenWidth = CGFloat(rng.int(in: 1_000...3_000))
            let screenHeight = CGFloat(rng.int(in: 700...2_000))
            let screen = NSRect(
                x: CGFloat(rng.int(in: -500...500)),
                y: CGFloat(rng.int(in: -300...300)),
                width: screenWidth,
                height: screenHeight
            )
            let monitor = NSRect(
                x: screen.minX + CGFloat(rng.int(in: 0...Int(screenWidth - 437))),
                y: screen.minY + CGFloat(rng.int(in: 0...Int(screenHeight - 520))),
                width: 437,
                height: 520
            )
            let companion = TypeRacingWindowLayout.frameToLeft(of: monitor, on: screen)

            #expect(companion.size == size, "seed=\(seed) iteration=\(iteration)")
            #expect(companion.minX >= screen.minX + margin - 0.001, "seed=\(seed) iteration=\(iteration)")
            #expect(companion.maxX <= screen.maxX - margin + 0.001, "seed=\(seed) iteration=\(iteration)")
            #expect(companion.minY >= screen.minY + margin - 0.001, "seed=\(seed) iteration=\(iteration)")
            #expect(companion.maxY <= screen.maxY - margin + 0.001, "seed=\(seed) iteration=\(iteration)")

            let leftX = monitor.minX - size.width - gap
            let rightX = monitor.maxX + gap
            let leftFits = leftX >= screen.minX + margin
            let rightFits = rightX + size.width <= screen.maxX - margin
            if leftFits {
                #expect(companion.minX == leftX, "seed=\(seed) iteration=\(iteration) should stay left")
                #expect(!companion.intersects(monitor), "seed=\(seed) iteration=\(iteration)")
            } else if rightFits {
                #expect(companion.minX == rightX, "seed=\(seed) iteration=\(iteration) should flip right")
                #expect(!companion.intersects(monitor), "seed=\(seed) iteration=\(iteration)")
            } else {
                #expect(companion.minX == screen.minX + margin, "seed=\(seed) iteration=\(iteration) fallback")
            }
        }
    }

    private func assertVisibleInvariants(
        engine: TypeRacingGameEngine,
        laneWidth: CGFloat,
        streamStartX: CGFloat,
        context: String
    ) {
        let charWidth = TypeRacingGameEngine.charWidth
        let glyphs = engine.visibleGlyphItems()

        let expectedIndices = engine.streamText.indices.filter { index in
            let x = streamStartX + CGFloat(index) * charWidth - engine.streamOffset
            return x > -charWidth && x < laneWidth + charWidth * 2
        }
        #expect(glyphs.map(\.index) == expectedIndices, "\(context) indices")
        let pixelOffset = (engine.streamOffset - engine.streamBaseFraction).rounded(.up)
        for (glyph, index) in zip(glyphs, expectedIndices) {
            let expectedState: TypeRacingCharState = index < engine.streamIndex
                ? .typed
                : (index == engine.streamIndex ? .current : .pending)
            let baseX = streamStartX + CGFloat(index) * charWidth
            #expect(glyph.character == engine.streamText[index], "\(context) character index=\(index)")
            #expect(glyph.state == expectedState, "\(context) state index=\(index)")
            #expect(glyph.baseX == baseX, "\(context) x index=\(index)")
            // 视图像素对齐与旧逐字形 floor(baseX - offset) 完全等价。
            let oldSnappedX = (baseX - engine.streamOffset).rounded(.down)
            let newSnappedX = glyph.baseX.rounded(.down) - pixelOffset
            #expect(newSnappedX == oldSnappedX, "\(context) pixel alignment index=\(glyph.index)")
        }
        #expect(engine.streamIndex >= 0 && engine.streamIndex <= engine.streamText.count, "\(context) streamIndex")
    }

    private func keyEvent(
        _ keyCode: UInt16,
        shift: Bool,
        capsLock: Bool,
        command: Bool,
        control: Bool
    ) -> NSEvent {
        var flags = NSEvent.ModifierFlags()
        if shift { flags.insert(.shift) }
        if capsLock { flags.insert(.capsLock) }
        if command { flags.insert(.command) }
        if control { flags.insert(.control) }
        return NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}
