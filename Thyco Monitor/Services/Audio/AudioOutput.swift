import CoreAudio

/// 不支持原生声像的设备，以较响声道为基准。静音时无法从两个零反推出偏移。
nonisolated struct StereoLevels: Equatable {
    let left: Float32
    let right: Float32

    var peak: Float32 { max(left, right) }
    var balance: Double? {
        guard peak > 0 else { return nil }
        return Double((right - left) / peak) * 50
    }

    init(left: Float32, right: Float32) {
        self.left = left
        self.right = right
    }

    init(peak: Float32, balance: Double) {
        let pan = Float32(min(50, max(-50, balance)) / 50)
        left = peak * (1 - max(0, pan))
        right = peak * (1 + min(0, pan))
    }
}

/// 缓存当前输出设备可写的控制项。设备变化时重建，拖动过程中只读写标量。
struct AudioOutput {
    let id: AudioDeviceID
    private let hasPan: Bool
    private let hasMaster: Bool
    private let hasMute: Bool
    private let channels: [UInt32]

    init(id: AudioDeviceID, channelCount: UInt32) {
        self.id = id
        hasMaster = Self.canWrite(id, kAudioDevicePropertyVolumeScalar)
        hasPan = Self.canWrite(id, kAudioDevicePropertyStereoPan)
        hasMute = Self.canWrite(id, kAudioDevicePropertyMute)
        let count = min(max(channelCount, 2), 32)
        channels = (1...count).filter { Self.canWrite(id, kAudioDevicePropertyVolumeScalar, channel: $0) }
    }

    private var supportsStereoLevels: Bool {
        !hasPan && channels.starts(with: [1, 2])
    }

    private var stereoLevels: StereoLevels? {
        guard supportsStereoLevels,
              let left = scalar(kAudioDevicePropertyVolumeScalar, channel: 1),
              let right = scalar(kAudioDevicePropertyVolumeScalar, channel: 2) else { return nil }
        return StereoLevels(left: left, right: right)
    }

    /// 一次读取同时计算音量和平衡，避免分别读取时左右声道处于不同状态。
    func levels() -> (volume: Double?, balance: Double?) {
        let stereo = stereoLevels
        let balance = hasPan
            ? scalar(kAudioDevicePropertyStereoPan).map { Double($0) * 100 - 50 }
            : stereo?.balance
        let volume: Float32?
        if hasMaster {
            volume = scalar(kAudioDevicePropertyVolumeScalar)
        } else if let stereo {
            volume = stereo.peak
        } else {
            volume = scalar(kAudioDevicePropertyVolumeScalar, channel: channels.first ?? 0)
        }
        return (volume.map { Double($0) * 100 }, balance)
    }

    var isMuted: Bool {
        var address = Self.address(kAudioDevicePropertyMute)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    func setVolume(_ percent: Double, balance: Double) -> Bool {
        let value = Float32(percent / 100)
        // 先静音再归零，恢复时先写入目标音量再解除静音。
        if value == 0 { setMute(true) }
        var changed = false
        if hasMaster {
            changed = write(kAudioDevicePropertyVolumeScalar, value: value)
        } else {
            let stereo = StereoLevels(peak: value, balance: balance)
            for channel in channels {
                let gain = supportsStereoLevels && channel <= 2 ? (channel == 1 ? stereo.left : stereo.right) : value
                if write(kAudioDevicePropertyVolumeScalar, channel: channel, value: gain) { changed = true }
            }
        }
        if value > 0, changed || (!hasMaster && channels.isEmpty) { setMute(false) }
        return changed
    }

    func setBalance(_ balance: Double) -> Bool {
        if hasPan {
            return write(kAudioDevicePropertyStereoPan, value: Float32((balance + 50) / 100))
        }
        guard let current = stereoLevels else { return false }
        // 静音时只记住偏移，恢复音量时再应用，不能因拖动平衡而发出声音。
        guard current.peak > 0 else { return true }
        let target = StereoLevels(peak: current.peak, balance: balance)
        let left = write(kAudioDevicePropertyVolumeScalar, channel: 1, value: target.left)
        let right = write(kAudioDevicePropertyVolumeScalar, channel: 2, value: target.right)
        return left && right
    }

    private func setMute(_ muted: Bool) {
        guard hasMute else { return }
        var address = Self.address(kAudioDevicePropertyMute)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private static func address(_ selector: AudioObjectPropertySelector, channel: UInt32 = 0) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: channel)
    }

    private static func canWrite(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector, channel: UInt32 = 0) -> Bool {
        var address = address(selector, channel: channel)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &address)
            && AudioObjectIsPropertySettable(id, &address, &settable) == noErr && settable.boolValue
    }

    private func scalar(_ selector: AudioObjectPropertySelector, channel: UInt32 = 0) -> Float32? {
        var address = Self.address(selector, channel: channel)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              value.isFinite else { return nil }
        return min(1, max(0, value))
    }

    private func write(_ selector: AudioObjectPropertySelector, channel: UInt32 = 0, value: Float32) -> Bool {
        var address = Self.address(selector, channel: channel)
        var scalar = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr
    }
}
