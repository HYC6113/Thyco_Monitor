import Foundation
import Testing
import os
@testable import Thyco_Monitor

/// 模拟设备离线、换代与单个传感器缺失。每次打开都记录连接所属的设备代次。
private nonisolated final class SensorBus: Sendable {
    struct State {
        var generation = 0
        var opened = 0
        var closed = 0
        var infoReads = 0
        var missing = false
        var offline = false
        var fanCount: UInt8 = 1
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    func open() -> SMCConnection? {
        state.withLock {
            guard !$0.offline else { return nil }
            $0.opened += 1
            return Connection(bus: self, generation: $0.generation)
        }
    }

    private final class Connection: SMCConnection {
        let bus: SensorBus
        let generation: Int

        init(bus: SensorBus, generation: Int) {
            self.bus = bus
            self.generation = generation
        }

        deinit { bus.state.withLock { $0.closed += 1 } }

        func call(input: inout SMCKeyData, output: inout SMCKeyData) -> Bool {
            let info = input.data8 == 9
            let state = bus.state.withLock {
                if info { $0.infoReads += 1 }
                return $0
            }
            guard !state.offline, state.generation == generation else { return false }
            if state.missing {
                output.result = 1
                return true
            }
            let count = input.key == 0x464E756D // FNum
            if info {
                output.keyInfo.dataType = count ? 0x75693820 : 0x75693136 // ui8 / ui16
                output.keyInfo.dataSize = count ? 1 : 2
            } else {
                output.bytes.0 = count ? state.fanCount : 0x04
                output.bytes.1 = 0xB0 // 1200 RPM
            }
            return true
        }
    }
}

struct SMCServiceTests {
    @Test func replacingServiceInvalidatesConnectionAndSensorCaches() throws {
        let bus = SensorBus()
        let service = SMCService { bus.open() }
        try #require(service.primaryFanRPM() == 1200)
        bus.state.withLock { $0.generation += 1 }
        _ = service.primaryFanRPM()
        try #require(bus.state.withLock { $0.closed } == 1)
        try #require(service.primaryFanRPM() == 1200)
        try #require(bus.state.withLock { $0.infoReads } == 4)
    }

    @Test func arbitraryServiceOutagesRecoverWithoutLeakingPorts() throws {
        let seed = propertySeed(0x5EC)
        var rng = SeededGenerator(seed: seed)
        let bus = SensorBus()
        do {
            let service = SMCService { bus.open() }
            for i in 0..<propertyCaseCount(0x5EC) {
                let offline = rng.bool()
                let count = rng.element(of: [UInt8(1), 2, 4])
                bus.state.withLock {
                    $0.offline = offline
                    $0.missing = !offline
                    $0.fanCount = count
                }
                let before = bus.state.withLock { $0.closed }
                try #require(service.primaryFanRPM() == nil, "seed=\(seed) iteration=\(i)")
                if !offline { try #require(bus.state.withLock { $0.closed } == before) }
                bus.state.withLock {
                    $0.offline = false
                    $0.missing = false
                }
                try #require(service.primaryFanRPM() == 1200, "seed=\(seed) iteration=\(i)")
                try #require(bus.state.withLock { $0.opened - $0.closed } == 1)
            }
        }
        #expect(bus.state.withLock { $0.opened == $0.closed })
    }

    @Test func concurrentSamplingAndReconnectKeepOneLiveConnection() {
        let bus = SensorBus()
        do {
            let service = SMCService { bus.open() }
            DispatchQueue.concurrentPerform(iterations: 1_024) { i in
                switch i % 8 {
                case 0: bus.state.withLock { $0.generation += 1 }
                case 1, 2: _ = service.cpuTemperatureCelsius()
                case 3, 4: _ = service.dcInPower()
                default: _ = service.primaryFanRPM()
                }
            }
            _ = service.primaryFanRPM()
            #expect(service.primaryFanRPM() == 1200)
            #expect(bus.state.withLock { $0.opened - $0.closed } == 1)
        }
        #expect(bus.state.withLock { $0.opened == $0.closed })
    }
}
