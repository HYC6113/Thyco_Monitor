import CoreAudio
import Foundation
import Testing
@testable import Thyco_Monitor

struct AudioOutputTests {
    @Test func quietDeviceKeepsItsPeakWhenPannedOrCentered() {
        let low = StereoLevels(left: 0.2, right: 0.2)
        let panned = StereoLevels(peak: low.peak, balance: 25)
        #expect(panned == StereoLevels(left: 0.1, right: 0.2))
        #expect(StereoLevels(peak: panned.peak, balance: 0) == low)
        #expect(StereoLevels(peak: low.peak, balance: -50) == StereoLevels(left: 0.2, right: 0))
    }

    @Test func volumeChangesPreserveBalanceAcrossMute() throws {
        let initial = StereoLevels(left: 0.2, right: 0.05)
        let pan = try #require(initial.balance)
        #expect(pan == -37.5)
        let silent = StereoLevels(peak: 0, balance: pan)
        #expect(silent.balance == nil)
        let restored = StereoLevels(peak: 0.4, balance: silent.balance ?? pan)
        #expect(restored == StereoLevels(left: 0.4, right: 0.1))
    }

    @Test func stereoReadWriteRoundTripsAtEverySliderPosition() throws {
        for percent in 0...100 {
            let volume = Float(percent) / 100
            for position in -50...50 {
                let levels = StereoLevels(peak: volume, balance: Double(position))
                let context = "percent=\(percent) position=\(position)"
                try #require(levels.peak == volume && min(levels.left, levels.right) >= 0, "\(context)")
                if percent == 0 {
                    try #require(levels.balance == nil, "\(context)")
                } else {
                    let actual = try #require(levels.balance)
                    try #require(abs(actual - Double(position)) < 0.00001, "\(context)")
                }
            }
        }
    }

    @Test func arbitraryChannelReadbackPreservesRatioAcrossVolumeChanges() throws {
        let seed = propertySeed(0x57EAE0)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<propertyCaseCount(0x57EAE0) {
            let left = Float(rng.double(in: 0...1))
            let right = Float(rng.double(in: 0...1))
            let original = StereoLevels(left: left, right: right)
            let pan = try #require(original.balance)
            let volume = Float(rng.double(in: 0...1))
            let updated = StereoLevels(peak: volume, balance: pan)
            // 用叉积比较方向，避免除以很小的声道音量。
            let cross = Double(left) * Double(updated.right) - Double(right) * Double(updated.left)
            try #require(updated.peak == volume && abs(cross) <= 2e-7 * Double(original.peak) * Double(volume),
                         "seed=\(seed) iteration=\(iteration) left=\(left) right=\(right) volume=\(volume)")
        }
    }

    @Test func streamConfigurationsRespectActualLengthDuringHotPlug() throws {
        let seed = propertySeed(0xA0D102)
        var rng = SeededGenerator(seed: seed)
        let header = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
        for iteration in 0..<propertyCaseCount(0xA0D102) {
            let count = rng.int(in: 1...16)
            var data = Data(count: header)
            withUnsafeBytes(of: UInt32(count)) { data.replaceSubrange(0..<4, with: $0) }
            var expected: UInt64 = 0
            for _ in 0..<count {
                let channels = rng.chance(0.1) ? UInt32.max : UInt32(rng.int(in: 0...16))
                let buffer = AudioBuffer(mNumberChannels: channels, mDataByteSize: 0, mData: nil)
                withUnsafeBytes(of: buffer) { data.append(contentsOf: $0) }
                expected += UInt64(channels)
            }
            let truncated = rng.int(in: 0...(data.count - 1))
            try data.withUnsafeBytes { raw in
                try #require(AudioCatalog.channelCount(in: raw) == (UInt32(exactly: expected) ?? 0))
                for size in [0, header, truncated, data.count - 1] {
                    let prefix = UnsafeRawBufferPointer(rebasing: raw.prefix(size))
                    try #require(AudioCatalog.channelCount(in: prefix) == 0, "seed=\(seed) i=\(iteration) size=\(size)")
                }
            }
        }
    }

    @MainActor
    @Test func repeatedListeningDoesNotKeepManagerAlive() async throws {
        weak var released: AudioManager?
        do {
            let manager = AudioManager()
            released = manager
            for _ in 0..<3 {
                // 同一轮主线程执行期间开关再开，只有最后一次启动才允许交付设备状态。
                manager.start()
                manager.stop()
                var received = false
                manager.onStateChanged = { received = true }
                manager.start()
                let deadline = ContinuousClock.now.advanced(by: .seconds(4))
                while !received && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try #require(received)
                #expect((0...100).contains(manager.volume))
                #expect((-50...50).contains(manager.balance))
                manager.stop()
            }
        }
        #expect(released == nil)
    }
}
