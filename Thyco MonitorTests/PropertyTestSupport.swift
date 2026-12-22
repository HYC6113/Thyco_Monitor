import Foundation

/// 轻量、可复现的属性测试配置，不引入第三方依赖。
/// 深跑：`TEST_RUNNER_THYCO_PROPERTY_ITERATIONS=2000 TEST_RUNNER_THYCO_PROPERTY_SEED=... xcodebuild ... test`
/// （`xcodebuild` 会把 `TEST_RUNNER_` 前缀剥离后传给测试宿主。）
enum PropertyVerification {
    static var configuredIterations: Int {
        let raw = ProcessInfo.processInfo.environment["THYCO_PROPERTY_ITERATIONS"] ?? ""
        return max(1, Int(raw) ?? 100)
    }

    static var configuredSeed: UInt64 {
        let raw = ProcessInfo.processInfo.environment["THYCO_PROPERTY_SEED"] ?? ""
        return UInt64(raw) ?? 0x6A09_E667_F3BC_C908
    }

    /// 每个属性用不同 salt，避免同一轮里所有序列共享相同前缀。
    static func seed(_ salt: UInt64) -> UInt64 {
        configuredSeed &+ salt &* 0x9E37_79B9_7F4A_7C15
    }
}

/// SplitMix64：固定种子、跨平台确定；失败信息里会带 seed 和迭代序号，可直接复现。
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        guard range.lowerBound < range.upperBound else { return range.lowerBound }
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool() -> Bool {
        next() & 1 == 0
    }

    mutating func chance(_ probability: Double) -> Bool {
        Double(next() >> 11) * 0x1.0p-53 < probability
    }

    mutating func double(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * Double(next() >> 11) * 0x1.0p-53
    }

    mutating func element<T>(of values: [T]) -> T {
        values[int(in: 0...(values.count - 1))]
    }
}

/// 输出每次迭代的 seed/iteration，失败时直接复制信息即可复现同一用例。
func propertyCaseCount(_ salt: UInt64) -> Int {
     PropertyVerification.configuredIterations
}

func propertySeed(_ salt: UInt64) -> UInt64 {
    PropertyVerification.seed(salt)
}

extension SeededGenerator {
    mutating func uint64Value() -> UInt64 {
        next()
    }
}
