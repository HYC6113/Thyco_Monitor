import Foundation
import Observation

enum TypeRacingPhase: Equatable {
    case ready
    case playing
    case caught
}

nonisolated enum TypeRacingCharState: Equatable {
    case typed
    case current
    case pending
}

/// 打字带光栅化所需的稳定字形描述：`baseX` 不含滚动偏移，因此只有可见范围或状态变化时才需要重建。
nonisolated struct TypeRacingGlyphItem: Identifiable, Equatable {
    let index: Int
    let character: Character
    let baseX: CGFloat
    let state: TypeRacingCharState

    var id: Int { index }
}

/// 持有字符流的写时复制快照。滚动时只更新边界，SwiftUI 需要某个字形时才计算其位置。
nonisolated struct TypeRacingGlyphs: RandomAccessCollection, Equatable {
    let text: ArraySlice<Character>
    let cursor: Int
    let origin: CGFloat
    var startIndex: Int { text.startIndex }
    var endIndex: Int { text.endIndex }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.startIndex == rhs.startIndex && lhs.origin == rhs.origin
            && lhs.cursor == rhs.cursor && lhs.text == rhs.text
    }

    subscript(index: Int) -> TypeRacingGlyphItem {
        let state: TypeRacingCharState = index < cursor ? .typed : (index == cursor ? .current : .pending)
        let x = origin + CGFloat(index) * TypeRacingGameEngine.charWidth
        return TypeRacingGlyphItem(index: index, character: text[index], baseX: x, state: state)
    }
}

@MainActor
@Observable
final class TypeRacingGameEngine {
    nonisolated static let charWidth: CGFloat = 14
    static let catchLineX: CGFloat = 24
    static let laneHeight: CGFloat = 60
    /// 开局时追车落后玩家的小数圈比例（赛道长度的六分之一）
    static let startTrackGapFraction: CGFloat = 1 / 6

    private(set) var phase: TypeRacingPhase = .ready
    /// 沿用原来 60 Hz 时的计分尺度。累计后取整，避免逐帧舍入或压缩字符流影响成绩。
    var distanceMeters: Int { Int((elapsed * 60).rounded()) + correctCharacters * 2 }
    private var correctCharacters = 0
    private(set) var streamOffset: CGFloat = 0
    private(set) var streamText: [Character] = []
    private(set) var streamIndex = 0
    private(set) var wrongFlash = false
    private(set) var bestDistanceMeters: Int = 0
    private(set) var roadTravel: CGFloat = 0

    /// 平滑后的打字余量，避免打对字符时间距突变
    private var smoothedHeadroom: CGFloat = 0

    /// 环形跑道：每圈对应的行程单位
    private let travelPerLap: CGFloat = 300

    /// 玩家车在跑道上的位置（0...1 为一圈）
    var runnerTrackPhase: CGFloat {
        (roadTravel / travelPerLap).truncatingRemainder(dividingBy: 1)
    }

    /// 所有字形基准位置共享的小数部分；视图像素对齐时用它换算整数滚动偏移。
    var streamBaseFraction: CGFloat {
        streamStartX - streamStartX.rounded(.down)
    }

    /// 追车在跑道上的位置（落后玩家若干比例）
    var chaserTrackPhase: CGFloat {
        var phase = runnerTrackPhase - displayedChaserLapGap
        if phase < 0 { phase += 1 }
        return phase
    }

    private var laneWidth: CGFloat = 500
    private var streamStartX: CGFloat = 360
    private var elapsed: TimeInterval = 0
    private var elapsedError: TimeInterval = 0
    private var wrongFlashTask: Task<Void, Never>?

    private let baseScrollSpeed: CGFloat = 28
    private let maxScrollSpeed: CGFloat = 48
    private let speedRampDuration: TimeInterval = 110
    private let minStreamLength = 160
    /// 已离屏字符积压超过该阈值时触发数组压缩
    private let maxConsumedBacklog = 512
    /// 追车间距平滑系数（越大越快贴近真实余量，越小越柔和）
    private let chaserGapSmoothingRate: CGFloat = 7

    func configureLaneWidth(_ width: CGFloat) {
        laneWidth = max(320, width)
        streamStartX = laneWidth * 0.68
        if phase == .ready {
            streamOffset = 0
        }
    }

    func prepare() {
        bestDistanceMeters = TypeRacingHighScoreStore.best()
        reset(to: .ready)
    }

    func restart() {
        reset(to: .playing)
    }

    /// 清除 UserDefaults 中的游戏本地记录（如最佳里程）
    func clearLocalSavedData() {
        TypeRacingHighScoreStore.clearAll()
        bestDistanceMeters = 0
    }

    /// 清除进行中的副作用（如错误闪烁），面板关闭时调用。
    func teardown() {
        wrongFlashTask?.cancel()
        wrongFlashTask = nil
        wrongFlash = false
    }

    func tick(delta: TimeInterval) {
        guard phase == .playing, delta > 0, delta < 0.5 else { return }

        // Kahan 补偿求和，减少高刷新率下累计时间略低于半米取整边界的误差。
        let corrected = delta - elapsedError
        let next = elapsed + corrected
        elapsedError = (next - elapsed) - corrected
        elapsed = next
        let travel = currentScrollSpeed(at: elapsed) * CGFloat(delta)
        streamOffset += travel
        roadTravel += travel

        advanceSmoothedHeadroom(delta: delta)
        ensureStreamBuffer()
        compactConsumedStreamIfNeeded()
        checkCaught()
    }

    func handleInput(_ raw: String) {
        for scalar in raw.unicodeScalars {
            handleSingleInput(Character(scalar))
        }
    }

    private func handleSingleInput(_ raw: Character) {
        guard let input = TypeRacingTextFactory.normalizedInput(raw) else { return }

        switch phase {
        case .ready:
            if input == " " { restart() }
        case .playing:
            guard TypeRacingTextFactory.isTypingCharacter(input) else { return }
            guard streamIndex < streamText.count else { return }
            let expected = streamText[streamIndex]

            if input == expected {
                streamIndex += 1
                correctCharacters += 1
                advanceSmoothedHeadroom(delta: 1.0 / 60.0)
                ensureStreamBuffer()
                checkCaught()
            } else {
                // 已通过 isTypingCharacter 过滤，此处必为可打印字符（非换行）。
                triggerWrongFlash()
            }
        case .caught:
            if input == " " || input == "\n" {
                restart()
            }
        }
    }

    /// x ∈ (-字符宽度, 轨道宽度 + 两个字符宽度)，两个边界均不包含。
    func visibleGlyphItems() -> TypeRacingGlyphs {
        let text = streamText
        let origin = streamStartX
        let offset = streamOffset
        let width = Self.charWidth
        // 反推下标时加减顺序与绘制不同，恰好贴边可能相差一个字符。两端各多取一格，再按绘制坐标裁切。
        func x(_ index: Int) -> CGFloat { origin + CGFloat(index) * width - offset }
        var left = min(text.count, max(0, Int(floor((offset - origin) / width)) - 1))
        var right = min(text.count, Int(ceil((offset - origin + laneWidth + 2 * width) / width)) + 1)
        while left < right, x(left) <= -width { left += 1 }
        while left < right, x(right - 1) >= laneWidth + 2 * width { right -= 1 }
        let range = left..<right
        return TypeRacingGlyphs(text: text[range], cursor: min(streamIndex, range.upperBound), origin: origin)
    }

    // MARK: - Private

    private func reset(to phase: TypeRacingPhase) {
        teardown()
        self.phase = phase
        elapsed = 0
        elapsedError = 0
        correctCharacters = 0
        streamOffset = 0
        roadTravel = 0
        streamIndex = 0
        streamText = Array(TypeRacingTextFactory.initialStream())
        smoothedHeadroom = targetTypingHeadroom
    }

    private func endRun() {
        phase = .caught
        bestDistanceMeters = TypeRacingHighScoreStore.saveIfHigher(distanceMeters)
    }

    private func currentCharX() -> CGFloat {
        streamStartX + CGFloat(streamIndex) * Self.charWidth - streamOffset
    }

    private var maxTypingHeadroom: CGFloat {
        max(1, streamStartX - Self.catchLineX)
    }

    private var targetTypingHeadroom: CGFloat {
        max(0, currentCharX() - Self.catchLineX)
    }

    /// 追车与玩家在圈上的弧长间距（1 = 整圈），由平滑余量驱动
    private var displayedChaserLapGap: CGFloat {
        switch phase {
        case .ready:
            return Self.startTrackGapFraction
        case .playing:
            let fraction = min(1, smoothedHeadroom / maxTypingHeadroom)
            return fraction * Self.startTrackGapFraction
        case .caught:
            return 0
        }
    }

    private func advanceSmoothedHeadroom(delta: TimeInterval) {
        guard phase == .playing, delta > 0 else { return }
        let target = targetTypingHeadroom
        let alpha = min(1, CGFloat(delta) * chaserGapSmoothingRate)
        smoothedHeadroom += (target - smoothedHeadroom) * alpha
    }

    private func currentScrollSpeed(at elapsed: TimeInterval) -> CGFloat {
        let progress = min(1, max(0, elapsed / speedRampDuration))
        return baseScrollSpeed + (maxScrollSpeed - baseScrollSpeed) * CGFloat(progress)
    }

    private func checkCaught() {
        guard phase == .playing, currentCharX() <= Self.catchLineX else { return }
        endRun()
    }

    private func triggerWrongFlash() {
        wrongFlash = true
        wrongFlashTask?.cancel()
        wrongFlashTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            wrongFlash = false
        }
    }

    /// 保证未打字符缓冲不少于 `minStreamLength`，不足时持续补足。
    private func ensureStreamBuffer() {
        while streamText.count - streamIndex < minStreamLength {
            streamText.append(contentsOf: TypeRacingTextFactory.appendChunk())
        }
    }

    /// 丢弃已滚出屏幕左侧的已打字符，避免长时间游玩时 `streamText` 无限增长。
    /// 通过同步减少 `streamOffset` 保证剩余字符的绘制位置完全不变。
    private func compactConsumedStreamIfNeeded() {
        guard streamIndex > maxConsumedBacklog else { return }

        // 离屏判定：x = streamStartX + i * charWidth - streamOffset <= -charWidth
        let lastOffscreenIndex = Int(floor((streamOffset - streamStartX - Self.charWidth) / Self.charWidth))
        let dropCount = min(streamIndex, lastOffscreenIndex)
        guard dropCount > maxConsumedBacklog else { return }

        streamText.removeFirst(dropCount)
        streamIndex -= dropCount
        streamOffset -= CGFloat(dropCount) * Self.charWidth
    }
}

// MARK: - Text factory

enum TypeRacingTextFactory {
    static let letters: [Character] = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let digits: [Character] = Array("0123456789")
    /// ASCII 英文标点。空格留给开始和重开，不进入字符流。
    static let punctuation: [Character] = Array("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
    static let charset: [Character] = letters + digits + punctuation
    private static let allowedInput = Set(charset)

    static func isTypingCharacter(_ character: Character) -> Bool {
        guard let normalized = normalizedInput(character) else { return false }
        return allowedInput.contains(normalized)
    }

    /// 保留字母大小写。全角 ASCII 与弯引号先折成半角，再和字符流逐字比对。
    static func normalizedInput(_ character: Character) -> Character? {
        if character == "\n" || character == "\r" { return character }
        if character == "\u{3000}" { return " " }
        if character == "。" || character == "｡" { return "." }
        if character == "“" || character == "”" { return "\"" }
        if character == "‘" || character == "’" { return "'" }

        let folded = foldFullwidthASCII(character) ?? character
        guard folded.unicodeScalars.count == 1 else { return nil }
        return folded
    }

    private static func foldFullwidthASCII(_ character: Character) -> Character? {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1,
              (0xFF01...0xFF5E).contains(scalar.value),
              let ascii = Unicode.Scalar(scalar.value - 0xFEE0)
        else { return nil }
        return Character(ascii)
    }

    static func initialStream() -> String {
        var result = ""
        while result.count < 140 {
            result += appendChunk()
        }
        return result
    }

    static func appendChunk() -> String {
        let length = Int.random(in: 4...11)
        var chunk = ""
        chunk.reserveCapacity(length + 1)
        for _ in 0..<length {
            chunk.append(charset.randomElement()!)
        }
        return chunk
    }
}

enum TypeRacingHighScoreStore {
    private static let key = "typeRacing.best"

    static func best() -> Int {
        UserDefaults.standard.integer(forKey: key)
    }

    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    @discardableResult
    static func saveIfHigher(_ score: Int) -> Int {
        let current = best()
        let updated = max(current, score)
        if updated > current {
            UserDefaults.standard.set(updated, forKey: key)
        }
        return updated
    }
}
