import Foundation

nonisolated enum ByteFormatting {
    private static let byteUnits: [(threshold: Double, name: String)] = [
        (1_099_511_627_776, "TB"),
        (1_073_741_824, "GB"),
        (1_048_576, "MB"),
        (1_024, "KB")
    ]
    private static let rateUnits: [(threshold: Double, name: String)] = [
        (1_000_000_000, "GB/s"),
        (1_000_000, "MB/s"),
        (1_000, "KB/s")
    ]

    static func formatBytes(_ bytes: UInt64, decimals: Int = 1) -> String {
        let value = Double(bytes)
        guard value >= 1_024 else { return "\(bytes) B" }

        var unitIndex = byteUnits.firstIndex { value >= $0.threshold } ?? byteUnits.count - 1
        var scaled = value / byteUnits[unitIndex].threshold
        // 四舍五入后到下一档时提升单位，避免 1024.0 MB / 1024.0 GB 这类越界读数。
        let factor = pow(10, Double(decimals))
        if unitIndex > 0, (scaled * factor).rounded() / factor >= 1_024 {
            unitIndex -= 1
            scaled = value / byteUnits[unitIndex].threshold
        }
        return String(format: "%.\(decimals)f %@", scaled, byteUnits[unitIndex].name)
    }

    static func formatBytesPerSecond(_ bytesPerSecond: Double) -> String {
        let absValue = abs(bytesPerSecond)
        guard absValue >= 1_000 else {
            return String(format: "%@%.1f KB/s", signPrefix(bytesPerSecond), absValue / 1_000)
        }

        var unitIndex = rateUnits.firstIndex { absValue >= $0.threshold } ?? rateUnits.count - 1
        var scaled = bytesPerSecond / rateUnits[unitIndex].threshold
        if unitIndex > 0, (abs(scaled) * 10).rounded() / 10 >= 1_000 {
            unitIndex -= 1
            scaled = bytesPerSecond / rateUnits[unitIndex].threshold
        }
        return String(format: "%@%.1f %@", signPrefix(bytesPerSecond), abs(scaled), rateUnits[unitIndex].name)
    }

    private static func signPrefix(_ value: Double) -> String {
        value < 0 ? "-" : ""
    }

    /// 磁盘容量展示（1000 进制，与系统设置 / 柠檬清理一致）
    static func decimalGBValue(_ bytes: UInt64) -> String {
        String(Int((Double(bytes) / 1_000_000_000).rounded()))
    }

    static func formatDecimalGB(_ bytes: UInt64) -> String {
        "\(decimalGBValue(bytes)) GB"
    }

    static func formatTemperature(_ celsius: Double?) -> String {
        guard let celsius else { return "—" }
        return String(format: "%.0f", celsius)
    }

    static func formatPercent(_ value: Double) -> String {
        String(format: "%.0f", value)
    }

    static func formatRPM(_ rpm: Int?) -> String {
        guard let rpm else { return "—" }
        return "\(rpm)"
    }
}
