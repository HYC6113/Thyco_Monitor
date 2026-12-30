import Foundation
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：字节/速率单位进位与阈值舍入（v1.8.1 + 2026-12-16 边界修复）。
@Suite(.serialized)
struct FormattingPropertyTests {
    @Test func formattedBytesNeverExposeOutOfRangeUnitValues() throws {
        let seed = propertySeed(0xB17E5)
        let count = propertyCaseCount(0xB17E5)
        var rng = SeededGenerator(seed: seed)
        let factorByUnit: [String: Double] = [
            "KB": 1_024,
            "MB": 1_048_576,
            "GB": 1_073_741_824,
            "TB": 1_099_511_627_776
        ]

        for iteration in 0..<count {
            let decimals = rng.int(in: 0...3)
            let value = rng.uint64Value()
            let text = ByteFormatting.formatBytes(value, decimals: decimals)
            let parts = text.split(separator: " ", omittingEmptySubsequences: false)
            #expect(parts.count == 2, "seed=\(seed) iteration=\(iteration) text=\(text)")

            if value < 1_024 {
                #expect(text == "\(value) B", "seed=\(seed) iteration=\(iteration)")
                continue
            }
            guard parts.count == 2, let numeric = Double(parts[0]), let factor = factorByUnit[String(parts[1])] else {
                Issue.record("unparseable bytes format \(text), seed=\(seed) iteration=\(iteration)")
                continue
            }
            let unit = String(parts[1])
            #expect(numeric.isFinite && numeric > 0, "seed=\(seed) iteration=\(iteration) text=\(text)")
            if unit != "TB" {
                #expect(numeric < 1_024, "seed=\(seed) iteration=\(iteration) text=\(text) value=\(value)")
            }
            let numericParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            let fractionalDigits = numericParts.count == 2 ? numericParts[1].count : 0
            #expect(unit == "KB" || unit == "MB" || unit == "GB" || unit == "TB", "seed=\(seed) iteration=\(iteration)")
            #expect(fractionalDigits == decimals, "seed=\(seed) iteration=\(iteration) text=\(text)")
            // 显示值回乘单位后，应落在原始值的显示精度误差内；不能漏掉半档或进位到下一档却不换单位。
            let tolerance = 0.5 * factor * pow(10, -Double(decimals)) + 1e-6
            #expect(
                abs(numeric * factor - Double(value)) <= tolerance,
                "seed=\(seed) iteration=\(iteration) text=\(text) value=\(value) numeric=\(numeric) tolerance=\(tolerance)"
            )
        }
    }

    @Test func formattedBytesAreMonotonicAndBoundariesPromote() throws {
        let seed = propertySeed(0xB17E5 + 1)
        let count = propertyCaseCount(0xB17E5 + 1)
        var rng = SeededGenerator(seed: seed)
        let boundaries: [UInt64] = [
            1_023, 1_024, 1_048_575, 1_048_576, 1_073_741_823, 1_073_741_824,
            1_099_511_627_775, 1_099_511_627_776, 2_097_151, 2_097_152
        ]
        let factorByUnit: [String: Double] = [
            "KB": 1_024, "MB": 1_048_576, "GB": 1_073_741_824, "TB": 1_099_511_627_776
        ]

        for decimals in 0...3 {
            var values = boundaries + (0..<count).map { _ in rng.uint64Value() }
            values.sort()
            var previous = -Double.infinity
            for value in values {
                let text = ByteFormatting.formatBytes(value, decimals: decimals)
                let represented: Double
                if value < 1_024 {
                    represented = Double(value)
                } else {
                    let parts = text.split(separator: " ")
                    guard parts.count == 2, let numeric = Double(parts[0]), let factor = factorByUnit[String(parts[1])] else {
                        Issue.record("unparseable bytes format \(text) value=\(value)")
                        continue
                    }
                    represented = numeric * factor
                    if String(parts[1]) != "TB" {
                        #expect(numeric < 1_024, "text=\(text) value=\(value) decimals=\(decimals)")
                    }
                }
                #expect(represented >= previous - 1e-6, "non-monotonic: value=\(value) text=\(text) decimals=\(decimals)")
                previous = represented
            }
        }

        #expect(ByteFormatting.formatBytes(1_073_741_823, decimals: 1) == "1.0 GB")
        #expect(ByteFormatting.formatBytes(1_099_511_627_775, decimals: 1) == "1.0 TB")
        #expect(ByteFormatting.formatBytes(1_048_575, decimals: 1) == "1.0 MB")
    }

    @Test func formattedRatesRespectDecimalThresholdsAndSignSymmetry() throws {
        let seed = propertySeed(0x8A7E5)
        let count = propertyCaseCount(0x8A7E5)
        var rng = SeededGenerator(seed: seed)
        let factorByUnit: [String: Double] = [
            "KB/s": 1_000, "MB/s": 1_000_000, "GB/s": 1_000_000_000
        ]
        let boundaries: [Double] = [
            0, 0.01, 999.94, 999.949, 999.95, 999.999,
            999_949, 999_950, 999_999,
            999_999_949, 999_999_950, 999_999_999
        ]

        for iteration in 0..<count {
            let magnitude = iteration < boundaries.count
                ? boundaries[iteration]
                : rng.double(in: 0...5_000_000_000)
            let positiveText = ByteFormatting.formatBytesPerSecond(magnitude)
            let negativeText = ByteFormatting.formatBytesPerSecond(-magnitude)
            if magnitude == 0 {
                #expect(positiveText == "0.0 KB/s", "seed=\(seed) iteration=\(iteration)")
                #expect(negativeText == "0.0 KB/s", "seed=\(seed) iteration=\(iteration)")
            } else {
                #expect(negativeText == "-\(positiveText)", "seed=\(seed) iteration=\(iteration) positive=\(positiveText) negative=\(negativeText)")
            }

            let parts = positiveText.split(separator: " ", omittingEmptySubsequences: false)
            #expect(parts.count == 2, "seed=\(seed) iteration=\(iteration) text=\(positiveText)")
            guard parts.count == 2, let numeric = Double(parts[0]), let factor = factorByUnit[String(parts[1])] else {
                Issue.record("unparseable rate format \(positiveText), seed=\(seed) iteration=\(iteration)")
                continue
            }
            let unit = String(parts[1])
            #expect(numeric.isFinite && numeric >= 0, "seed=\(seed) iteration=\(iteration) text=\(positiveText)")
            if unit != "GB/s" {
                #expect(numeric < 1_000, "seed=\(seed) iteration=\(iteration) text=\(positiveText) magnitude=\(magnitude)")
            }
            let numericParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            let fractionalDigits = numericParts.count == 2 ? numericParts[1].count : 0
            #expect(fractionalDigits == 1, "seed=\(seed) iteration=\(iteration) text=\(positiveText)")
            // 一位小数的舍入误差不能超过 0.05 个当前单位。
            let tolerance = 0.05 * factor + 1e-6
            #expect(
                abs(numeric * factor - magnitude) <= tolerance,
                "seed=\(seed) iteration=\(iteration) text=\(positiveText) magnitude=\(magnitude) tolerance=\(tolerance)"
            )
        }
    }

    @Test func rateFormattingIsMonotonicAcrossUnitPromotions() throws {
        let seed = propertySeed(0x8A7E5 + 1)
        var rng = SeededGenerator(seed: seed)
        let factorByUnit: [String: Double] = [
            "KB/s": 1_000, "MB/s": 1_000_000, "GB/s": 1_000_000_000
        ]
        let boundaries: [Double] = [
            0, 999.949, 999.95, 999.999, 999_949, 999_950, 999_999,
            999_999_949, 999_999_950, 999_999_999, 1_000_000_000
        ]
        let values = (boundaries + (0..<150).map { _ in rng.double(in: 0...5_000_000_000) }).sorted()
        var previous = -Double.infinity
        for value in values {
            let text = ByteFormatting.formatBytesPerSecond(value)
            let parts = text.split(separator: " ")
            guard parts.count == 2, let numeric = Double(parts[0]), let factor = factorByUnit[String(parts[1])] else {
                Issue.record("unparseable rate format \(text) value=\(value)")
                continue
            }
            let represented = numeric * factor
            #expect(represented >= previous - 1e-6, "non-monotonic: value=\(value) text=\(text)")
            previous = represented
        }
        #expect(ByteFormatting.formatBytesPerSecond(999_950) == "1.0 MB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_999) == "1.0 MB/s")
        #expect(ByteFormatting.formatBytesPerSecond(999_999_950) == "1.0 GB/s")
    }

    @Test func decimalGigabyteFormattingIsMonotonicAndRounded() {
        let seed = propertySeed(0x6B)
        var rng = SeededGenerator(seed: seed)
        let values = (0..<250).map { _ in rng.uint64Value() }.sorted()
        var previous = -1
        for value in values {
            let text = ByteFormatting.formatDecimalGB(value)
            guard text.hasSuffix(" GB"), let represented = Int(text.dropLast(3)) else {
                Issue.record("unparseable decimal GB text: \(text)")
                continue
            }
            let expected = Int((Double(value) / 1_000_000_000).rounded())
            #expect(represented == expected, "value=\(value) text=\(text)")
            #expect(represented >= previous, "non-monotonic value=\(value) text=\(text)")
            previous = represented
        }
        #expect(ByteFormatting.formatDecimalGB(999_499_999) == "1 GB")
        #expect(ByteFormatting.formatDecimalGB(999_500_000) == "1 GB")
        #expect(ByteFormatting.formatDecimalGB(1_499_999_999) == "1 GB")
        #expect(ByteFormatting.formatDecimalGB(1_500_000_000) == "2 GB")
    }
}
