import Darwin
import Foundation

/// 与活动监视器「内存压力」图一致的三档系统压力（`kern.memorystatus_vm_pressure_level`）。
enum MemoryPressureLevel: Equatable, Sendable {
    case normal
    case warn
    case critical

    /// 读取当前系统内存压力（`kern.memorystatus_vm_pressure_level`）。
    nonisolated static func current() -> MemoryPressureLevel {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .normal
        }
        switch level {
        case 2: return .warn
        case 4: return .critical
        default: return .normal
        }
    }
}

struct MemorySnapshot {
    let physicalDisplay: String
    let usedDisplay: String
    let cachedDisplay: String
    let swapDisplay: String
    let appDisplay: String
    let wiredDisplay: String
    let compressedDisplay: String
    let pressureLevel: MemoryPressureLevel

    nonisolated static func unavailable(pressureLevel: MemoryPressureLevel) -> MemorySnapshot {
        MemorySnapshot(
            physicalDisplay: "—",
            usedDisplay: "—",
            cachedDisplay: "—",
            swapDisplay: "—",
            appDisplay: "—",
            wiredDisplay: "—",
            compressedDisplay: "—",
            pressureLevel: pressureLevel
        )
    }
}

/// `vm_statistics64` 中参与展示的页计数，单独抽出便于对计算口径做穷举/属性验证。
nonisolated struct MemoryPageCounts: Equatable, Sendable {
    var wired: UInt64
    var compressed: UInt64
    var purgeable: UInt64
    var fileBacked: UInt64
    var free: UInt64
    var speculative: UInt64
    var internalPages: UInt64
}

nonisolated struct MemoryUsage: Equatable, Sendable {
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let availableBytes: UInt64
    let usedBytes: UInt64
}

/// 内存监控：与「活动监视器 › 内存」标签页使用相同的系统数据源与计算公式。
enum MemoryMonitor {
    /// 页大小与物理内存在运行期不会变化，只取一次。
    nonisolated private static let pageSize: UInt64 = {
        var size: vm_size_t = 0
        guard host_page_size(MachHost.port, &size) == KERN_SUCCESS, size > 0 else {
            return UInt64(getpagesize())
        }
        return UInt64(size)
    }()

    nonisolated private static let physicalMemory = ProcessInfo.processInfo.physicalMemory
    nonisolated private static let physicalDisplay = ByteFormatting.formatBytes(physicalMemory, decimals: 0)

    nonisolated static func snapshot() -> MemorySnapshot {
        guard let stats = vmStatistics64() else {
            // 页统计读取失败时数值显示占位符，但内存压力是独立 sysctl，仍应展示真实压力灯。
            return .unavailable(pressureLevel: .current())
        }

        let counts = MemoryPageCounts(
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count),
            purgeable: UInt64(stats.purgeable_count),
            fileBacked: UInt64(stats.external_page_count),
            free: UInt64(stats.free_count),
            speculative: UInt64(stats.speculative_count),
            internalPages: UInt64(stats.internal_page_count)
        )
        let usage = usage(from: counts, pageSize: pageSize, physicalMemory: physicalMemory)

        return MemorySnapshot(
            physicalDisplay: physicalDisplay,
            usedDisplay: ByteFormatting.formatBytes(usage.usedBytes, decimals: 1),
            cachedDisplay: ByteFormatting.formatBytes(usage.cachedBytes, decimals: 1),
            swapDisplay: ByteFormatting.formatBytes(swapUsedBytes(), decimals: 0),
            appDisplay: ByteFormatting.formatBytes(usage.appBytes, decimals: 1),
            wiredDisplay: ByteFormatting.formatBytes(usage.wiredBytes, decimals: 1),
            compressedDisplay: ByteFormatting.formatBytes(usage.compressedBytes, decimals: 1),
            pressureLevel: MemoryPressureLevel.current()
        )
    }

    /// 纯计算口径：与系统页统计分离，属性测试可遍历任意页计数/页大小/物理内存。
    nonisolated static func usage(
        from counts: MemoryPageCounts,
        pageSize: UInt64,
        physicalMemory: UInt64
    ) -> MemoryUsage {
        let wired = counts.wired * pageSize
        let compressed = counts.compressed * pageSize
        let purgeable = counts.purgeable * pageSize
        let fileBacked = counts.fileBacked * pageSize

        // 已用细分：与活动监视器 breakdown 一致（单次 host_statistics64 快照，避免 sysctl 混读）
        let internalBytes = counts.internalPages * pageSize
        let appMemory = internalBytes > purgeable ? internalBytes - purgeable : 0
        // 文件缓存 = File-backed + Purgeable
        let cached = fileBacked + purgeable
        // 已用 = 物理内存 − 可用内存 − 文件缓存；可用 = (free − speculative) × 页大小
        // 活动监视器底部「已使用内存」走此恒等式，而非简单相加 App+联动+压缩（两者约差 1GB 属正常分类口径差）
        let available = counts.free > counts.speculative
            ? (counts.free - counts.speculative) * pageSize
            : 0
        let used = physicalMemory > available + cached
            ? physicalMemory - available - cached
            : appMemory + wired + compressed

        return MemoryUsage(
            appBytes: appMemory,
            wiredBytes: wired,
            compressedBytes: compressed,
            cachedBytes: cached,
            availableBytes: available,
            usedBytes: used
        )
    }

    /// 读取失败返回 nil，由调用方展示不可用，不能把全零结构代入公式误报为“内存已用满”。
    nonisolated private static func vmStatistics64() -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(MachHost.port, HOST_VM_INFO64, intPointer, &count)
            }
        }

        return result == KERN_SUCCESS ? stats : nil
    }

    nonisolated private static func swapUsedBytes() -> UInt64 {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else { return 0 }
        return swap.xsu_used
    }
}
