import AppKit
import Testing
@testable import Thyco_Monitor

@MainActor
@Suite(.serialized)
struct ResourceLifetimeTests {
    private final class Owner {}

    @Test func malformedBatteryTelemetryNeverOverflowsOrSuppliesNegativeWatts() throws {
        let seed = propertySeed(0xBA77)
        var rng = SeededGenerator(seed: seed)
        let bounds = [Int.min, -1, 0, 1, 500, 5_000, 20_000, Int.max / 2, Int.max]
        for i in 0..<(bounds.count * bounds.count + propertyCaseCount(0xBA77)) {
            let current = i < bounds.count * bounds.count ? bounds[i / bounds.count] : rng.int(in: 1...50_000)
            let voltage = i < bounds.count * bounds.count ? bounds[i % bounds.count] : rng.int(in: 1...50_000)
            let watts = BatteryMonitor.watts(current: current, voltage: voltage)
            if current <= 0 || voltage <= 0 || current > Int.max / voltage {
                try #require(watts == nil)
            } else {
                let product = current * voltage
                let rounded = product / 1_000_000 + (product % 1_000_000 >= 500_000 ? 1 : 0)
                try #require(watts == (rounded > 0 ? rounded : nil), "seed=\(seed) iteration=\(i)")
            }
        }
    }

    @Test func powerNotificationChurnDoesNotAccumulateReceiveRights() throws {
        // 统计本进程的接收权而非 RSS。多组中取最小增量，避免其他并行套件的初始化噪声。
        func receiveRights() throws -> Int {
            var names: mach_port_name_array_t?
            var types: mach_port_type_array_t?
            var count: mach_msg_type_number_t = 0
            var typeCount: mach_msg_type_number_t = 0
            let result = mach_port_names(mach_task_self_, &names, &count, &types, &typeCount)
            try #require(result == KERN_SUCCESS)
            defer {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: names)), vm_size_t(count) * 4)
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: types)), vm_size_t(typeCount) * 4)
            }
            let receiveMask = UInt32(1) << (16 + MACH_PORT_RIGHT_RECEIVE)
            return UnsafeBufferPointer(start: types, count: Int(typeCount)).filter { $0 & receiveMask != 0 }.count
        }

        let observer = BatteryPowerSourceObserver()
        observer.start {}
        observer.stop()
        var growth: [Int] = []
        for _ in 0..<4 {
            let before = try receiveRights()
            for _ in 0..<64 {
                observer.start {}
                observer.stop()
            }
            growth.append(try receiveRights() - before)
        }
        #expect(growth.contains { $0 < 4 }, "receive right growth=\(growth)")
    }

    @Test func rapidlyRestartedSamplersOnlyDeliverTheCurrentBaseline() async throws {
        let seed = propertySeed(0xC01D)
        var rng = SeededGenerator(seed: seed)
        let scheduler = MonitorUpdateScheduler()
        defer { scheduler.stop() }
        @MainActor final class DeliveryLog {
            var session = 0
            var stale = 0
        }
        let log = DeliveryLog()
        var baselines: [Bool] = []
        for _ in 0..<min(128, propertyCaseCount(0xC01D)) {
            log.session += 1
            scheduler.start { [sessionID = log.session] _ in
                if log.session != sessionID { log.stale += 1 }
            }
            if rng.bool() { await Task.yield() }
            if rng.bool() { scheduler.stop() }
        }
        log.session += 1
        scheduler.start { sample in
            if case .fast(let value) = sample { baselines.append(value.isBaseline) }
        }
        let timeout = ContinuousClock.now + .seconds(6)
        while baselines.count < 2 && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        scheduler.stop()
        try #require(baselines.prefix(2) == [true, false], "seed=\(seed)")
        #expect(log.stale == 0)
    }

    @Test func stoppingSamplingReleasesClientEvenWhenWorkIsInFlight() throws {
        let scheduler = MonitorUpdateScheduler()
        for iteration in 0..<32 {
            weak var released: Owner?
            do {
                let owner = Owner()
                released = owner
                scheduler.start { [owner] _ in _ = owner }
                scheduler.stop()
                scheduler.stop()
            }
            try #require(released == nil, "iteration=\(iteration)")
        }
    }

    @Test func removedOverlayWindowsAndTheirDismissActionsAreReleased() async throws {
        var overlays = ScreenCleanOverlays()
        let seed = propertySeed(0xD15A)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<min(propertyCaseCount(0xD15A), 64) {
            weak var action: Owner?
            weak var window: NSWindow?
            autoreleasepool {
                let client = Owner()
                action = client
                let frames = (0..<rng.int(in: 1...4)).map { index in
                    NSRect(x: (index - 1) * 800, y: -100, width: 800, height: 600)
                }
                overlays.update(frames: frames, language: .chs) { [client] in _ = client }
                window = overlays.windows.first
                overlays.removeAll()
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while (action != nil || window != nil) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(action == nil && window == nil, "seed=\(seed) iteration=\(iteration)")
        }
    }
}
