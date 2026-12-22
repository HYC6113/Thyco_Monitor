import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：打字流字符集、可见字符/压缩不变量、字形像素对齐与伴生面板布局。
@MainActor
@Suite(.serialized)
struct GamePropertyTests {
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

    @Test func visibleCharactersCoverExactlyTheOnscreenStreamInEveryState() {
        let seed = propertySeed(0x715B1E)
        let count = propertyCaseCount(0x715B1E)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<count {
            let engine = TypeRacingGameEngine()
            engine.prepare(language: rng.bool() ? .chs : .eng)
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
            engine.prepare(language: .eng)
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
        let visible = engine.visibleCharacters()
        let glyphs = engine.visibleGlyphItems()

        let expectedIndices = engine.streamText.indices.filter { index in
            let x = streamStartX + CGFloat(index) * charWidth - engine.streamOffset
            return x > -charWidth && x < laneWidth + charWidth * 2
        }
        #expect(visible.map(\.index) == expectedIndices, "\(context) indices")
        #expect(Set(visible.map(\.index)).count == visible.count, "\(context) duplicate indices")
        #expect(glyphs.map(\.index) == visible.map(\.index), "\(context) glyph indices")
        #expect(glyphs.map(\.character) == visible.map(\.character), "\(context) glyph characters")

        for (glyph, character) in zip(glyphs, visible) {
            let expectedState: TypeRacingCharState = glyph.index < engine.streamIndex
                ? .typed
                : (glyph.index == engine.streamIndex ? .current : .pending)
            #expect(glyph.state == expectedState, "\(context) state index=\(glyph.index)")
            #expect(character.state == expectedState, "\(context) character state index=\(glyph.index)")
            #expect(
                abs(character.x - (glyph.baseX - engine.streamOffset)) < 1e-9,
                "\(context) x/baseX index=\(glyph.index)"
            )
            // 视图像素对齐与旧逐字形 floor(baseX - offset) 完全等价。
            let oldSnappedX = (glyph.baseX - engine.streamOffset).rounded(.down)
            let pixelOffset = (engine.streamOffset - engine.streamBaseFraction).rounded(.up)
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
