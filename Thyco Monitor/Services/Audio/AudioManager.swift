import AudioToolbox
import CoreAudio
import Foundation

private enum ListenerEvent: Hashable {
    case outputDevice
    case inputDevice
    case devices
    case volume
    case mute
}

private struct PropertyListener {
    let objectID: AudioObjectID
    let address: AudioObjectPropertyAddress
    let token: AudioListenerToken
}

/// 保留注册令牌并把它作为稳定的 `clientData` 交给 CoreAudio；注销时必须传入同一令牌地址。
private nonisolated final class AudioListenerToken: @unchecked Sendable {
    let onEvent: @MainActor @Sendable () -> Void

    init(onEvent: @escaping @MainActor @Sendable () -> Void) {
        self.onEvent = onEvent
    }
}

private nonisolated enum AudioListenerBridge {
    static let callback: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let clientData else { return noErr }
        let token = Unmanaged<AudioListenerToken>.fromOpaque(clientData).takeUnretainedValue()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                token.onEvent()
            }
        }
        return noErr
    }
}

/// 音频控制（移植自 Thyco_精简版 AudioManager 的 System Sound 能力）
@MainActor
final class AudioManager {
    var onStateChanged: (() -> Void)?

    private(set) var balance: Double = 0
    private(set) var volume: Double = 50
    private(set) var outputDevices: [AudioDevice] = []
    private(set) var inputDevices: [AudioDevice] = []
    private(set) var selectedOutputDeviceID: AudioDeviceID?
    private(set) var selectedInputDeviceID: AudioDeviceID?

    private var isRunning = false
    private var volumeListenerDeviceID: AudioDeviceID?
    private var volumeRegistrations: [PropertyListener] = []
    private var systemRegistrations: [PropertyListener] = []
    private var pendingEvents: Set<ListenerEvent> = []
    private var isRefreshScheduled = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshOutputDevices()
        refreshInputDevices()
        readCurrentOutputDevice()
        readCurrentInputDevice()
        readCurrentVolume()
        readCurrentBalance()
        installSystemListeners()
        notifyStateChanged()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        removeAllListeners()
        pendingEvents.removeAll()
        isRefreshScheduled = false
    }

    deinit {
        MainActor.assumeIsolated {
            removeAllListeners()
        }
    }

    func selectOutputDevice(id: AudioDeviceID) {
        guard let device = outputDevices.first(where: { $0.id == id }) else { return }
        setOutputDevice(device)
    }

    func selectInputDevice(id: AudioDeviceID) {
        guard let device = inputDevices.first(where: { $0.id == id }) else { return }
        setInputDevice(device)
    }

    func setOutputDevice(_ device: AudioDevice) {
        var deviceID = device.id
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &deviceID
        )

        guard status == noErr else { return }

        selectedOutputDeviceID = device.id
        registerVolumeListener(for: device.id)
        readCurrentVolume()
        readCurrentBalance()
        notifyStateChanged()
    }

    func setInputDevice(_ device: AudioDevice) {
        var deviceID = device.id
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &deviceID
        )

        guard status == noErr else { return }

        selectedInputDeviceID = device.id
        notifyStateChanged()
    }

    func setVolume(_ newVolume: Double) {
        guard let deviceID = effectiveOutputDeviceID() else { return }

        let clamped = max(0, min(100, newVolume.rounded()))
        let volumeValue = Float32(clamped / 100.0)

        if clamped <= 0 {
            setOutputMute(deviceID: deviceID, muted: true)
            _ = setMasterVolume(deviceID: deviceID, volume: 0)
            setAllChannelVolumes(deviceID: deviceID, volume: 0)
        } else {
            setOutputMute(deviceID: deviceID, muted: false)
            _ = setMasterVolume(deviceID: deviceID, volume: volumeValue)
            setAllChannelVolumes(deviceID: deviceID, volume: volumeValue)
        }

        volume = clamped
        notifyStateChanged()
    }

    func applyBalance(_ newBalance: Double) {
        balance = newBalance

        guard let deviceID = effectiveOutputDeviceID() else { return }

        let normalizedBalance = newBalance / 50.0
        let leftVolume: Float32
        let rightVolume: Float32

        if normalizedBalance <= 0 {
            leftVolume = 1.0
            rightVolume = Float32(1.0 + normalizedBalance)
        } else {
            leftVolume = Float32(1.0 - normalizedBalance)
            rightVolume = 1.0
        }

        if !applyStereoPan(deviceID: deviceID, balance: newBalance) {
            applyChannelVolumes(deviceID: deviceID, leftVolume: leftVolume, rightVolume: rightVolume)
        }

        notifyStateChanged()
    }

    // MARK: - Listeners

    private func installSystemListeners() {
        let defaultOutputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let registration = addListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            address: defaultOutputAddress,
            event: .outputDevice
        ) {
            systemRegistrations.append(registration)
        }

        let defaultInputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let registration = addListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            address: defaultInputAddress,
            event: .inputDevice
        ) {
            systemRegistrations.append(registration)
        }

        let devicesListAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let registration = addListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            address: devicesListAddress,
            event: .devices
        ) {
            systemRegistrations.append(registration)
        }
    }

    private func registerVolumeListener(for deviceID: AudioDeviceID) {
        if volumeListenerDeviceID == deviceID, !volumeRegistrations.isEmpty {
            return
        }

        removeVolumeListeners()

        let volumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            // 同时接收主音量和分声道音量变化，兼容仅有声道音量的设备。
            mElement: kAudioObjectPropertyElementWildcard
        )

        var installedAnyListener = false
        if let registration = addListener(objectID: deviceID, address: volumeAddress, event: .volume) {
            volumeRegistrations.append(registration)
            installedAnyListener = true
        }

        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if AudioObjectHasProperty(deviceID, &muteAddress) {
            if let registration = addListener(objectID: deviceID, address: muteAddress, event: .mute) {
                volumeRegistrations.append(registration)
                installedAnyListener = true
            }
        }

        // 只有至少一个监听真正注册成功时，才记录设备 ID；否则下次仍应允许重试。
        volumeListenerDeviceID = installedAnyListener ? deviceID : nil
    }

    /// CoreAudio 按 block 指针移除监听，Swift 闭包每次桥接都可能得到不同指针，导致监听器删不掉。
    /// 这里改用稳定的 C 函数指针 + 注册令牌，移除时传入完全相同的函数与上下文。
    private func addListener(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        event: ListenerEvent
    ) -> PropertyListener? {
        let token = AudioListenerToken { [weak self] in
            self?.enqueue(event)
        }
        var mutableAddress = address
        let status = AudioObjectAddPropertyListener(
            objectID,
            &mutableAddress,
            AudioListenerBridge.callback,
            Unmanaged.passUnretained(token).toOpaque()
        )
        guard status == noErr else { return nil }
        return PropertyListener(objectID: objectID, address: address, token: token)
    }

    private func removeListeners(_ registrations: [PropertyListener]) {
        for registration in registrations {
            var address = registration.address
            AudioObjectRemovePropertyListener(
                registration.objectID,
                &address,
                AudioListenerBridge.callback,
                Unmanaged.passUnretained(registration.token).toOpaque()
            )
        }
    }

    private func removeVolumeListeners() {
        removeListeners(volumeRegistrations)
        volumeRegistrations.removeAll()
        volumeListenerDeviceID = nil
    }

    private func removeAllListeners() {
        removeVolumeListeners()
        removeListeners(systemRegistrations)
        systemRegistrations.removeAll()
    }

    /// 一次滑块写入可能触发主音量、声道、静音多个通知；合并到同一轮主线程刷新。
    private func enqueue(_ event: ListenerEvent) {
        guard isRunning else { return }
        pendingEvents.insert(event)
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flushListenerEvents()
            }
        }
    }

    private func flushListenerEvents() {
        isRefreshScheduled = false
        guard isRunning else {
            pendingEvents.removeAll()
            return
        }
        let events = pendingEvents
        pendingEvents.removeAll()

        if events.contains(.devices) {
            refreshOutputDevices()
            refreshInputDevices()
        }
        if events.contains(.devices) || events.contains(.outputDevice) {
            readCurrentOutputDevice()
            readCurrentVolume()
            readCurrentBalance()
        }
        if events.contains(.devices) || events.contains(.inputDevice) {
            readCurrentInputDevice()
        }
        if events.contains(.volume) {
            readCurrentVolume()
            readCurrentBalance()
        }
        if events.contains(.mute) {
            readCurrentVolume()
        }
        notifyStateChanged()
    }

    // MARK: - Read State

    private func refreshOutputDevices() {
        outputDevices = sortedDevices(getAvailableOutputDevices())
    }

    private func refreshInputDevices() {
        inputDevices = sortedDevices(getAvailableInputDevices())
    }

    private func readCurrentOutputDevice() {
        guard let deviceID = getDefaultOutputDevice(),
              let device = makeAudioDevice(id: deviceID)
        else { return }

        selectedOutputDeviceID = deviceID
        if !outputDevices.contains(where: { $0.id == deviceID }) {
            outputDevices = sortedDevices(outputDevices + [device])
        }
        registerVolumeListener(for: deviceID)
    }

    private func readCurrentInputDevice() {
        guard let deviceID = getDefaultInputDevice(),
              let device = makeAudioDevice(id: deviceID)
        else { return }

        selectedInputDeviceID = deviceID
        if !inputDevices.contains(where: { $0.id == deviceID }) {
            inputDevices = sortedDevices(inputDevices + [device])
        }
    }

    private func sortedDevices(_ devices: [AudioDevice]) -> [AudioDevice] {
        devices.sorted { lhs, rhs in
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            let uidOrder = lhs.uid.localizedStandardCompare(rhs.uid)
            if uidOrder != .orderedSame { return uidOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private func readCurrentVolume() {
        guard let deviceID = effectiveOutputDeviceID() else { return }

        if isOutputMuted(deviceID: deviceID) {
            volume = 0
            return
        }

        if let scalar = outputVolume(deviceID: deviceID) {
            volume = scalar
        }
    }

    /// 读取未静音时的音量标量，供外部静音后恢复原音量；不会修改当前状态。
    func unmutedOutputVolume() -> Double? {
        guard let deviceID = effectiveOutputDeviceID() else { return nil }
        return outputVolume(deviceID: deviceID)
    }

    private func outputVolume(deviceID: AudioDeviceID) -> Double? {
        if let leftVolume = getChannelVolume(deviceID: deviceID, channel: 1),
           let rightVolume = getChannelVolume(deviceID: deviceID, channel: 2) {
            return Double((leftVolume + rightVolume) / 2.0) * 100.0
        }

        if let leftVolume = getChannelVolume(deviceID: deviceID, channel: 1) {
            return Double(leftVolume) * 100.0
        }

        if let masterVolume = getMasterVolume(deviceID: deviceID) {
            return Double(masterVolume) * 100.0
        }
        return nil
    }

    private func readCurrentBalance() {
        guard let deviceID = effectiveOutputDeviceID() else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStereoPan,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if AudioObjectHasProperty(deviceID, &address) {
            var pan: Float32 = 0.5
            var size = UInt32(MemoryLayout<Float32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &pan)
            if status == noErr {
                balance = Double(pan) * 100.0 - 50.0
                return
            }
        }

        if let leftVolume = getChannelVolume(deviceID: deviceID, channel: 1),
           let rightVolume = getChannelVolume(deviceID: deviceID, channel: 2) {
            balance = Double(rightVolume - leftVolume) * 50.0
        }
    }

    // MARK: - Volume / Balance Helpers

    private func effectiveOutputDeviceID() -> AudioDeviceID? {
        if let selectedOutputDeviceID { return selectedOutputDeviceID }
        return getDefaultOutputDevice()
    }

    @discardableResult
    private func setMasterVolume(deviceID: AudioDeviceID, volume: Float32) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return false }

        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue
        else { return false }

        var volumeValue = volume
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &volumeValue
        ) == noErr
    }

    @discardableResult
    private func setChannelVolume(deviceID: AudioDeviceID, channel: UInt32, volume: Float32) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )

        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue
        else { return false }

        var volumeValue = volume
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &volumeValue
        ) == noErr
    }

    private func getChannelVolume(deviceID: AudioDeviceID, channel: UInt32) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return nil }

        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr else {
            return nil
        }
        return volume
    }

    private func getMasterVolume(deviceID: AudioDeviceID) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return nil }

        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr else {
            return nil
        }
        return volume
    }

    private func setAllChannelVolumes(deviceID: AudioDeviceID, volume: Float32) {
        let channels = max(Int(outputChannelCount(for: deviceID)), 2)
        for channel in 1...min(channels, 32) {
            _ = setChannelVolume(deviceID: deviceID, channel: UInt32(channel), volume: volume)
        }
    }

    @discardableResult
    private func setOutputMute(deviceID: AudioDeviceID, muted: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return false }

        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue
        else { return false }

        var muteValue: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &muteValue
        ) == noErr
    }

    private func isOutputMuted(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return false }

        var muteValue: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muteValue) == noErr else {
            return false
        }
        return muteValue != 0
    }

    @discardableResult
    private func applyStereoPan(deviceID: AudioDeviceID, balance: Double) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStereoPan,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceID, &address) else { return false }

        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue
        else { return false }

        var pan = Float32((balance + 50.0) / 100.0)
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &pan
        ) == noErr
    }

    private func applyChannelVolumes(deviceID: AudioDeviceID, leftVolume: Float32, rightVolume: Float32) {
        let masterVolume = getMasterVolume(deviceID: deviceID) ?? 1.0
        _ = setChannelVolume(deviceID: deviceID, channel: 1, volume: leftVolume * masterVolume)
        _ = setChannelVolume(deviceID: deviceID, channel: 2, volume: rightVolume * masterVolume)
    }

    // MARK: - Device Discovery

    private func getDefaultOutputDevice() -> AudioDeviceID? {
        readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    private func getDefaultInputDevice() -> AudioDeviceID? {
        readDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    private func readDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var deviceID = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr else {
            return nil
        }
        return deviceID
    }

    private func getAvailableOutputDevices() -> [AudioDevice] {
        enumerateDevices { deviceID in
            guard outputChannelCount(for: deviceID) > 0 else { return nil }
            return makeAudioDevice(id: deviceID)
        }
    }

    private func getAvailableInputDevices() -> [AudioDevice] {
        enumerateDevices { deviceID in
            guard inputChannelCount(for: deviceID) > 0 else { return nil }
            return makeAudioDevice(id: deviceID)
        }
    }

    private func enumerateDevices(
        _ transform: (AudioDeviceID) -> AudioDevice?
    ) -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            return []
        }

        let deviceCount = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap(transform)
    }

    private func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
        channelCount(for: deviceID, scope: kAudioDevicePropertyScopeOutput)
    }

    private func inputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
        channelCount(for: deviceID, scope: kAudioDevicePropertyScopeInput)
    }

    private func channelCount(for deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        let bufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferListPointer) == noErr else {
            return 0
        }

        return UnsafeMutableAudioBufferListPointer(bufferListPointer)
            .reduce(0) { $0 + $1.mNumberChannels }
    }

    private func makeAudioDevice(id deviceID: AudioDeviceID) -> AudioDevice? {
        guard let name = copyStringProperty(deviceID, selector: kAudioDevicePropertyDeviceNameCFString) else {
            return nil
        }
        return AudioDevice(
            id: deviceID,
            name: name,
            uid: copyStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "",
            transport: AudioDeviceTransport(coreAudioValue: transportTypeValue(for: deviceID)),
            manufacturer: copyStringProperty(deviceID, selector: kAudioObjectPropertyManufacturer) ?? "",
            model: copyStringProperty(deviceID, selector: kAudioObjectPropertyModelName) ?? ""
        )
    }

    private func transportTypeValue(for deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return 0
        }
        return value
    }

    private func copyStringProperty(
        _ deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let value
        else {
            return nil
        }

        // CoreAudio 的 CFString 属性由调用方释放；交给 ARC 接管返回的 +1 引用。
        return value.takeRetainedValue() as String
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    var uid: String = ""
    var transport: AudioDeviceTransport = .unknown
    var manufacturer: String = ""
    var model: String = ""
}
