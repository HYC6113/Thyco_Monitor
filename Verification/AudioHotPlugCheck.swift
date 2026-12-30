// 单独编译，模拟 CoreAudio 服务及其主队列回调。设备 ID 只在本验证进程中生效。
import AudioToolbox
import Foundation

enum AppLanguage { case chs, eng }
typealias Address = AudioObjectPropertyAddress
nonisolated private let system = AudioObjectID(kAudioObjectSystemObject)
nonisolated private let devices = kAudioHardwarePropertyDevices
nonisolated private let restart = kAudioHardwarePropertyServiceRestarted

private nonisolated final class Hardware: @unchecked Sendable {
    let lock = NSLock()
    var output: UInt32 = 10
    var uid = 0
    var listeners: [UInt32: [UInt32: AudioObjectPropertyListenerBlock]] = [:]
    var added = 0
    var removed = 0
    var invalidated = 0
    var missingDevice = false
    var denyRegistration = false
    var denied = 0
    var writes = 0

    func emit(_ selector: UInt32) {
        let block = lock.withLock { listeners[system]?[selector] }
        precondition(block != nil, "missing listener \(selector)")
        var key = Address(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        block?(1, &key)
    }
}

nonisolated private let hw = Hardware()

nonisolated func AudioObjectAddPropertyListener(
    _ id: UInt32, _ key: inout Address, _ fn: @escaping AudioObjectPropertyListenerProc, _ ptr: UnsafeMutableRawPointer?
) -> OSStatus {
    hw.lock.withLock {
        if id != system && hw.denyRegistration {
            hw.denied += 1
            return -1
        }
        precondition(hw.listeners[id]?[key.mSelector] == nil, "duplicate registration")
        hw.listeners[id, default: [:]][key.mSelector] = { n, p in _ = fn(id, n, p, ptr) }
        hw.added += 1
        return noErr
    }
}

@discardableResult
nonisolated func AudioObjectRemovePropertyListener(
    _ id: UInt32, _ key: inout Address, _ fn: AudioObjectPropertyListenerProc, _ ptr: UnsafeMutableRawPointer?
) -> OSStatus {
    hw.lock.withLock {
        guard hw.listeners[id]?.removeValue(forKey: key.mSelector) != nil else { return -1 }
        hw.removed += 1
        return noErr
    }
}

nonisolated func AudioObjectHasProperty(_ id: UInt32, _ key: inout Address) -> Bool {
    key.mSelector == kAudioDevicePropertyVolumeScalar && (1...2).contains(key.mElement)
}

nonisolated func AudioObjectIsPropertySettable(_ id: UInt32, _ key: inout Address, _ writable: inout DarwinBoolean) -> OSStatus {
    writable = true
    return noErr
}

@discardableResult
nonisolated func AudioObjectSetPropertyData(
    _ id: UInt32, _ key: inout Address, _: UInt32, _: UnsafeRawPointer?, _: UInt32, _: UnsafeRawPointer
) -> OSStatus {
    hw.lock.withLock { hw.writes += 1 }
    return noErr
}

nonisolated func AudioObjectGetPropertyDataSize(
    _ id: UInt32, _ key: inout Address, _: UInt32, _: UnsafeRawPointer?, _ size: inout UInt32
) -> OSStatus {
    size = key.mSelector == devices ? 4 : UInt32(MemoryLayout<AudioBufferList>.size)
    return noErr
}

nonisolated func AudioObjectGetPropertyData(
    _ id: UInt32, _ key: inout Address, _: UInt32, _: UnsafeRawPointer?, _ size: inout UInt32,
    _ data: UnsafeMutableRawPointer
) -> OSStatus {
    hw.lock.withLock {
        guard id == system || (id == hw.output && !hw.missingDevice) else { return -1 }
        switch key.mSelector {
        case devices:
            if hw.output == 0 { size = 0 } else { data.storeBytes(of: hw.output, as: UInt32.self) }
        case kAudioHardwarePropertyDefaultOutputDevice:
            data.storeBytes(of: hw.output, as: UInt32.self)
        case kAudioDevicePropertyStreamConfiguration:
            guard key.mScope == kAudioDevicePropertyScopeOutput else { return -1 }
            let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
            data.storeBytes(of: AudioBufferList(mNumberBuffers: 1, mBuffers: buffer), as: AudioBufferList.self)
        case kAudioDevicePropertyDeviceNameCFString, kAudioDevicePropertyDeviceUID:
            let name = "USB-\(hw.uid)" as CFString
            data.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee = .passRetained(name)
        case kAudioDevicePropertyVolumeScalar:
            data.storeBytes(of: Float32(0), as: Float32.self)
        default: return -1
        }
        return noErr
    }
}

@main
struct HotPlugCheck {
    @MainActor static func main() async throws {
        let manager = AudioManager()
        var refreshes = 0
        manager.onStateChanged = { refreshes += 1 }
        func waitForChange(_ previous: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while refreshes == previous && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            precondition(refreshes > previous, "no refresh after \(previous)")
        }
        manager.start()
        try await waitForChange(0)
        precondition(manager.selectedOutputDeviceID == 10)
        let count = Int(CommandLine.arguments.last!) ?? 500
        for step in 1...count {
            if manager.selectedOutputDeviceID != nil {
                manager.applyBalance(25)
                precondition(manager.balance == 25)
            }
            let previous = refreshes
            let id: UInt32 = step.isMultiple(of: 5) ? 0 : (step.isMultiple(of: 3) ? 12 : 10)
            let reset = step.isMultiple(of: 7)
            let missing = step.isMultiple(of: 13)
            let expectedID = missing || id == 0 ? nil : id
            let stale = hw.lock.withLock {
                hw.uid = step
                hw.output = id
                hw.missingDevice = missing
                hw.denyRegistration = step.isMultiple(of: 19)
                return hw.listeners[system]?[devices]
            }
            // 同一 ID 也会换 UID。重启后不保证系统再补发设备变化通知。
            if reset {
                hw.emit(restart)
                hw.lock.withLock {
                    hw.invalidated += hw.listeners.values.map(\.count).reduce(0, +)
                    hw.listeners.removeAll()
                }
            } else {
                DispatchQueue.concurrentPerform(iterations: 1 + step % 17) { _ in hw.emit(devices) }
            }
            try await waitForChange(previous)
            guard manager.selectedOutputDeviceID == expectedID else {
                print("FAIL step=\(step) stale device=\(manager.selectedOutputDeviceID as Any) expected=\(expectedID as Any)")
                exit(2)
            }
            precondition(manager.outputDevices.map(\.uid) == (expectedID == nil ? [] : ["USB-\(step)"]))
            precondition(manager.balance == 0, "previous device balance survived step \(step)")
            if reset || step.isMultiple(of: 11) {
                manager.stop()
                let stopped = refreshes
                var key = Address(mSelector: devices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
                manager.start()
                try await waitForChange(stopped)
                let ready = refreshes
                stale?(1, &key)
                for _ in 0..<2 {
                    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                }
                precondition(refreshes == ready, "stale callback reached a new session")
            }
        }
        manager.stop()
        hw.lock.withLock {
            precondition(hw.writes == 0 && hw.added == hw.removed + hw.invalidated && hw.added > count)
            print("PASS hot-plug=\(count) restarts=\(count / 7) added=\(hw.added) removed=\(hw.removed) invalidated=\(hw.invalidated) denied=\(hw.denied)")
        }
    }
}
