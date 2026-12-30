import AudioToolbox
import CoreAudio
import Foundation
import os

private nonisolated enum ListenerEvent: Hashable, Sendable {
    case outputDevice, inputDevice, devices, levels, restart
}

/// CoreAudio 的 clientData 只携带不复用的注册编号，不指向 Swift 对象。
/// 即使回调晚于拔出或注销，主线程查不到该编号就直接丢弃。
private nonisolated final class PropertyListener: Sendable {
    private typealias Handler = @MainActor @Sendable () -> Void
    private struct Registry {
        var next: UInt = 0
        var handlers: [UInt: Handler] = [:]
    }
    private static let registry = OSAllocatedUnfairLock(initialState: Registry())
    private let objectID: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let token: UInt

    init?(objectID: AudioObjectID, address: AudioObjectPropertyAddress, onEvent: @escaping @MainActor @Sendable () -> Void) {
        let id = Self.registry.withLock {
            $0.next += 1
            $0.handlers[$0.next] = onEvent
            return $0.next
        }
        var key = address
        guard AudioObjectAddPropertyListener(objectID, &key, Self.callback, UnsafeMutableRawPointer(bitPattern: id)) == noErr else {
            Self.registry.withLock { $0.handlers[id] = nil }
            return nil
        }
        self.objectID = objectID
        self.address = address
        token = id
    }

    deinit {
        Self.registry.withLock { $0.handlers[token] = nil }
        var key = address
        AudioObjectRemovePropertyListener(objectID, &key, Self.callback, UnsafeMutableRawPointer(bitPattern: token))
    }

    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, context in
        let id = UInt(bitPattern: context)
        DispatchQueue.main.async {
            let handler = registry.withLock { $0.handlers[id] }
            handler?()
        }
        return noErr
    }
}

/// 负责系统设备选择、音量和平衡状态。界面隐藏后解除面板的全部监听。
@MainActor
final class AudioManager {
    var onStateChanged: (() -> Void)?

    private(set) var balance: Double = 0
    private(set) var volume: Double = 50
    private(set) var outputDevices: [AudioDevice] = []
    private(set) var inputDevices: [AudioDevice] = []
    private var output: AudioOutput?
    var selectedOutputDeviceID: AudioDeviceID? { output?.id }
    private(set) var selectedInputDeviceID: AudioDeviceID?

    private var isRunning = false
    private var startup: Task<Void, Never>?
    private var isReady: Bool { isRunning && startup == nil }
    private(set) var selectedOutputUID: String?
    private var volumeRegistrations: [PropertyListener] = []
    private var systemRegistrations: [PropertyListener] = []
    private var pendingEvents: Set<ListenerEvent> = []
    private var isRefreshScheduled = false

    deinit { startup?.cancel() }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        startup = Task { [weak self] in
            let initial = await Self.listenAndDiscover { [weak self] event in self?.enqueue(event) }
            guard !Task.isCancelled, let self, let initial else { return }
            self.systemRegistrations = initial.listeners
            self.startup = nil
            if self.pendingEvents.contains(.restart) {
                self.restart()
                return
            }
            // 枚举期间热插拔时重新取一次目录。默认设备和音量始终在监听就绪后按当前值读取。
            let catalog = self.pendingEvents.contains(.devices) ? AudioCatalog() : initial.catalog
            self.pendingEvents.removeAll()
            self.apply(catalog)
            self.readCurrentOutputDevice()
            self.readCurrentInputDevice()
            self.readLevels()
            self.onStateChanged?()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        startup?.cancel()
        startup = nil
        volumeRegistrations.removeAll()
        systemRegistrations.removeAll()
        pendingEvents.removeAll()
        isRefreshScheduled = false
    }

    /// 服务重置会清除所有监听，包括系统级属性。完整重建后再接受设备写入。
    private func restart() {
        stop()
        start()
    }

    func selectOutputDevice(id: AudioDeviceID) {
        guard isReady, let device = outputDevices.first(where: { $0.id == id }),
              setDefaultDevice(id, selector: kAudioHardwarePropertyDefaultOutputDevice) else { return }
        useOutput(device)
        readLevels()
        onStateChanged?()
    }

    func selectInputDevice(id: AudioDeviceID) {
        guard isReady, inputDevices.contains(where: { $0.id == id }),
              setDefaultDevice(id, selector: kAudioHardwarePropertyDefaultInputDevice) else { return }
        selectedInputDeviceID = id
        onStateChanged?()
    }

    private func setDefaultDevice(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> Bool {
        var deviceID = id
        var address = AudioCatalog.address(selector)
        return AudioObjectSetPropertyData(
            AudioCatalog.system, &address, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &deviceID
        ) == noErr
    }

    func setVolume(_ newVolume: Double) {
        guard isReady, let output else { return }
        let target = max(0, min(100, newVolume.rounded()))
        if output.setVolume(target, balance: balance) {
            volume = target
        } else {
            readLevels()
        }
        onStateChanged?()
    }

    func applyBalance(_ newBalance: Double) {
        guard isReady, let output else { return }
        let target = max(-50, min(50, newBalance))
        if output.setBalance(target) {
            balance = target
        } else {
            readLevels()
        }
        onStateChanged?()
    }

    // MARK: - Listeners

    /// 首次注册和设备枚举均涉及跨进程调用，放在后台完成。
    @concurrent
    nonisolated private static func listenAndDiscover(
        onEvent: @escaping @MainActor @Sendable (ListenerEvent) -> Void
    ) async -> (listeners: [PropertyListener], catalog: AudioCatalog)? {
        guard !Task.isCancelled else { return nil }
        let properties: [(AudioObjectPropertySelector, ListenerEvent)] = [
            (kAudioHardwarePropertyServiceRestarted, .restart),
            (kAudioHardwarePropertyDefaultOutputDevice, .outputDevice),
            (kAudioHardwarePropertyDefaultInputDevice, .inputDevice),
            (kAudioHardwarePropertyDevices, .devices)
        ]
        let listeners = properties.compactMap { selector, event in
            PropertyListener(objectID: AudioCatalog.system, address: AudioCatalog.address(selector)) { onEvent(event) }
        }
        guard !Task.isCancelled else { return nil }
        return (listeners, AudioCatalog())
    }

    private func registerVolumeListener(for deviceID: AudioDeviceID) {
        let properties: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementWildcard),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyStereoPan, kAudioObjectPropertyElementMain)
        ]
        volumeRegistrations = properties.compactMap { selector, element in
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element
            )
            if element != kAudioObjectPropertyElementWildcard && !AudioObjectHasProperty(deviceID, &address) {
                return nil
            }
            return PropertyListener(objectID: deviceID, address: address) { [weak self] in self?.enqueue(.levels) }
        }
    }

    /// 一次滑块写入可能触发主音量、声道、静音多个通知；合并到同一轮主线程刷新。
    private func enqueue(_ event: ListenerEvent) {
        guard isRunning else { return }
        if event == .restart, isReady {
            restart()
            return
        }
        pendingEvents.insert(event)
        guard isReady, !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flushListenerEvents()
            }
        }
    }

    private func flushListenerEvents() {
        isRefreshScheduled = false
        guard isReady, !pendingEvents.isEmpty else { return }
        let events = pendingEvents
        pendingEvents.removeAll()

        let outputChanged = events.contains(.devices) || events.contains(.outputDevice)
        if events.contains(.devices) {
            volumeRegistrations.removeAll()
            apply(AudioCatalog())
        }
        if outputChanged { readCurrentOutputDevice() }
        if events.contains(.devices) || events.contains(.inputDevice) { readCurrentInputDevice() }
        if outputChanged || events.contains(.levels) { readLevels() }
        onStateChanged?()
    }

    // MARK: - Read State

    private func apply(_ catalog: AudioCatalog) {
        outputDevices = catalog.outputs
        inputDevices = catalog.inputs
    }

    private func useOutput(_ device: AudioDevice) {
        let id = device.id
        let uid = device.uid
        if id != selectedOutputDeviceID || uid != selectedOutputUID {
            volumeRegistrations.removeAll()
            selectedOutputUID = uid
            volume = 0
            balance = 0
        }
        output = AudioOutput(id: id, channelCount: AudioCatalog.channels(id, kAudioDevicePropertyScopeOutput))
        if volumeRegistrations.isEmpty { registerVolumeListener(for: id) }
    }

    private func readCurrentOutputDevice() {
        guard let device = AudioCatalog.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice, in: &outputDevices) else {
            volumeRegistrations.removeAll()
            output = nil
            selectedOutputUID = nil
            volume = 0
            balance = 0
            return
        }
        useOutput(device)
    }

    private func readCurrentInputDevice() {
        selectedInputDeviceID = AudioCatalog.defaultDevice(kAudioHardwarePropertyDefaultInputDevice, in: &inputDevices)?.id
    }

    private func readLevels() {
        guard let output else { return }
        let current = output.levels()
        volume = output.isMuted ? 0 : current.volume ?? 0
        if let value = current.balance { balance = value }
    }

    func unmutedOutputVolume() -> Double? {
        isReady ? output?.levels().volume : nil
    }
}

/// 枚举、属性读取和排序不依赖主线程。一次遍历生成两个菜单，避免重复查设备描述。
nonisolated struct AudioCatalog {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    let outputs: [AudioDevice]
    let inputs: [AudioDevice]

    init() {
        var outputs: [AudioDevice] = []
        var inputs: [AudioDevice] = []
        for id in Self.deviceIDs() {
            guard let device = Self.device(id) else { continue }
            if Self.channels(id, kAudioDevicePropertyScopeOutput) > 0 { outputs.append(device) }
            if Self.channels(id, kAudioDevicePropertyScopeInput) > 0 { inputs.append(device) }
        }
        self.outputs = Self.sorted(outputs)
        self.inputs = Self.sorted(inputs)
    }

    static func sorted(_ devices: [AudioDevice]) -> [AudioDevice] {
        devices.sorted { lhs, rhs in
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            let uidOrder = lhs.uid.localizedStandardCompare(rhs.uid)
            if uidOrder != .orderedSame { return uidOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    /// 默认设备和目录分开发送通知。拔出后系统可能仍返回旧编号，只有能解析的设备才能被选中。
    static func defaultDevice(_ selector: AudioObjectPropertySelector, in devices: inout [AudioDevice]) -> AudioDevice? {
        let id = uint32(system, selector)
        guard id != kAudioObjectUnknown else { return nil }
        if let cached = devices.first(where: { $0.id == id }) { return cached }
        guard let current = device(id) else { return nil }
        devices = sorted(devices + [current])
        return current
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var key = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var key = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr else { return [] }
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard Int(size).isMultiple(of: stride) else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        guard !ids.isEmpty, AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / stride))
    }

    static func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> UInt32 {
        var key = address(kAudioDevicePropertyStreamConfiguration)
        key.mScope = scope
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &key, 0, nil, &size) == noErr, size > 0 else { return 0 }
        return withUnsafeTemporaryAllocation(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment) { buffer in
            guard let base = buffer.baseAddress,
                  AudioObjectGetPropertyData(id, &key, 0, nil, &size, base) == noErr else { return 0 }
            guard size <= buffer.count else { return 0 }
            return channelCount(in: UnsafeRawBufferPointer(start: base, count: Int(size)))
        }
    }

    /// 热插拔时以第二次调用实际返回的字节数为界，不能按过时的缓冲区容量遍历。
    static func channelCount(in bytes: UnsafeRawBufferPointer) -> UInt32 {
        let header = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers)!
        let stride = MemoryLayout<AudioBuffer>.stride
        guard bytes.count >= header else { return 0 }
        let count = Int(bytes.loadUnaligned(as: UInt32.self))
        guard count <= (bytes.count - header) / stride else { return 0 }
        var total = 0
        for i in 0..<count {
            let buffer = bytes.loadUnaligned(fromByteOffset: header + i * stride, as: AudioBuffer.self)
            total += Int(buffer.mNumberChannels)
        }
        return UInt32(exactly: total) ?? 0
    }

    static func device(_ id: AudioDeviceID) -> AudioDevice? {
        func string(_ selector: AudioObjectPropertySelector) -> String? {
            var key = address(selector)
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var value: Unmanaged<CFString>?
            guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr else { return nil }
            // CoreAudio 返回 +1 引用，由 ARC 接管。
            return value?.takeRetainedValue() as String?
        }
        guard let name = string(kAudioDevicePropertyDeviceNameCFString) else { return nil }
        return AudioDevice(
            id: id, name: name, uid: string(kAudioDevicePropertyDeviceUID) ?? "",
            transport: AudioDeviceTransport(coreAudioValue: uint32(id, kAudioDevicePropertyTransportType)),
            manufacturer: string(kAudioObjectPropertyManufacturer) ?? "",
            model: string(kAudioObjectPropertyModelName) ?? ""
        )
    }
}

nonisolated struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    var uid: String = ""
    var transport: AudioDeviceTransport = .unknown
    var manufacturer: String = ""
    var model: String = ""
}
