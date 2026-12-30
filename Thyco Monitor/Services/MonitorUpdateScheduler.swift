import Foundation

/// 一次快节拍采集到的全部指标
struct FastMetricsSample {
    let hardware: HardwareSnapshot
    let network: NetworkSnapshot
    let cpu: CPUSnapshot
    let memory: MemorySnapshot
    let battery: BatterySnapshot
    /// 重置后的首个样本只为 CPU / 网络建立差分基线，这两项读数无效；其余指标正常可用。
    let isBaseline: Bool
}

enum MonitorSample: Sendable {
    case fast(FastMetricsSample)
    case storage(StorageSnapshot)
    case battery(BatterySnapshot)
}

/// 快采样与电源通知共享串行队列，较慢的存储读取独立运行。结果按各队列的采样顺序交付。
@MainActor
final class MonitorUpdateScheduler {
    // 系统服务按进程串行访问。重建调度器时不再为每个实例同时启动一批阻塞的系统调用。
    private static let fastQueue = DispatchQueue(label: "com.thyco.monitor.scheduler.fast", qos: .utility)
    private static let storageQueue = DispatchQueue(label: "com.thyco.monitor.scheduler.storage", qos: .utility)
    private let batteryObserver = BatteryPowerSourceObserver()
    private var firstSample: DispatchWorkItem?
    private var fastTimer: DispatchSourceTimer?
    private var powerChanges: DispatchSourceUserDataOr?
    private var onSample: (@MainActor @Sendable (MonitorSample) -> Void)?
    private var storageTimer: DispatchSourceTimer?
    private var generation: UInt = 0

    func start(onSample: @escaping @MainActor @Sendable (MonitorSample) -> Void) {
        stop()
        self.onSample = onSample
        let current = generation
        let deliver: @Sendable (MonitorSample) -> Void = { [weak self] sample in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.onSample?(sample)
            }
        }

        (firstSample, fastTimer) = Self.startFastTimer(on: Self.fastQueue, deliver: deliver)
        // 同一批电源通知只要求一次最新读数，避免系统服务阻塞时积压大量采集任务。
        let power = DispatchSource.makeUserDataOrSource(queue: Self.fastQueue)
        power.setEventHandler { @Sendable in deliver(.battery(BatteryMonitor.snapshot())) }
        power.activate()
        powerChanges = power
        batteryObserver.start { power.or(data: 1) }

        let storage = DispatchSource.makeTimerSource(queue: Self.storageQueue)
        storage.schedule(deadline: .now(), repeating: .seconds(5), leeway: .milliseconds(500))
        storage.setEventHandler { @Sendable in deliver(.storage(StorageMonitor.snapshot())) }
        storage.activate()
        storageTimer = storage
    }

    func stop() {
        generation &+= 1
        onSample = nil
        batteryObserver.stop()
        powerChanges?.cancel()
        powerChanges = nil
        firstSample?.cancel()
        firstSample = nil
        fastTimer?.cancel()
        storageTimer?.cancel()
        fastTimer = nil
        storageTimer = nil
    }

    isolated deinit { stop() }

    /// 每次启动都拥有独立的差分基线与接口缓冲区。首采和定时回调只在同一串行队列调用此闭包。
    nonisolated private static func startFastTimer(
        on queue: DispatchQueue,
        deliver: @escaping @Sendable (MonitorSample) -> Void
    ) -> (DispatchWorkItem, DispatchSourceTimer) {
        var cpu = CPUMonitor()
        var network = NetworkMonitor()
        var isBaseline = true
        let sample = DispatchWorkItem {
            deliver(.fast(FastMetricsSample(
                hardware: HardwareMonitor.snapshot(),
                network: network.snapshot(),
                cpu: cpu.snapshot(),
                memory: MemoryMonitor.snapshot(),
                battery: BatteryMonitor.snapshot(),
                isBaseline: isBaseline
            )))
            isBaseline = false
        }
        queue.async(execute: sample)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler(handler: sample)
        timer.activate()
        return (sample, timer)
    }
}
