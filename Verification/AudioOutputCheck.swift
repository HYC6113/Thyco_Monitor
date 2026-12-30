// 单独与 AudioOutput.swift 编译。以下同名函数只在这个验证程序内替代 CoreAudio I/O。
import CoreAudio
import Foundation

typealias Address = AudioObjectPropertyAddress
private var channels: [UInt32: Float32] = [:]
private var muted = false
private var pan: Float32?

func AudioObjectHasProperty(_ id: UInt32, _ address: inout Address) -> Bool {
    precondition(id == kAudioObjectUnknown && address.mScope == kAudioDevicePropertyScopeOutput)
    switch address.mSelector {
    case kAudioDevicePropertyVolumeScalar: return channels[address.mElement] != nil
    case kAudioDevicePropertyStereoPan: return pan != nil && address.mElement == 0
    case kAudioDevicePropertyMute: return address.mElement == 0
    default: return false
    }
}

func AudioObjectIsPropertySettable(_ id: UInt32, _ address: inout Address, _ writable: inout DarwinBoolean) -> OSStatus {
    writable = true
    return noErr
}

func AudioObjectGetPropertyData(
    _ id: UInt32, _ address: inout Address, _: UInt32, _: UnsafeRawPointer?,
    _ size: inout UInt32, _ data: UnsafeMutableRawPointer
) -> OSStatus {
    guard AudioObjectHasProperty(id, &address) else { return -1 }
    precondition(size == 4)
    switch address.mSelector {
    case kAudioDevicePropertyMute: data.storeBytes(of: UInt32(muted ? 1 : 0), as: UInt32.self)
    case kAudioDevicePropertyStereoPan: data.storeBytes(of: pan!, as: Float32.self)
    default: data.storeBytes(of: channels[address.mElement]!, as: Float32.self)
    }
    return noErr
}

@discardableResult
func AudioObjectSetPropertyData(
    _ id: UInt32, _ address: inout Address, _: UInt32, _: UnsafeRawPointer?,
    _ size: UInt32, _ data: UnsafeRawPointer
) -> OSStatus {
    precondition(size == 4 && AudioObjectHasProperty(id, &address))
    switch address.mSelector {
    case kAudioDevicePropertyMute: muted = data.load(as: UInt32.self) != 0
    case kAudioDevicePropertyStereoPan: pan = data.load(as: Float32.self)
    default: channels[address.mElement] = data.load(as: Float32.self)
    }
    return noErr
}

@main
enum AudioOutputCheck {
    static func main() {
        channels = [1: 0, 2: 0]
        let output = AudioOutput(id: kAudioObjectUnknown, channelCount: 2)
        for volume in 0...100 {
            for offset in -50...50 {
                let level = Float32(volume) / 100
                let context = "volume=\(volume) offset=\(offset)"
                channels = [1: level, 2: level]
                muted = false
                precondition(output.setBalance(Double(offset)), context)
                precondition(max(channels[1]!, channels[2]!) == level, context)
                let read = output.levels()
                precondition(abs(read.volume! - Double(volume)) < 1e-5, context)
                if volume == 0 {
                    precondition(read.balance == nil && channels == [1: 0, 2: 0], context)
                } else {
                    precondition(abs(read.balance! - Double(offset)) < 1e-5, context)
                }

                // 静音时改变方向，再恢复到不同音量。用左右差 / 峰值检验比例。
                let target = -Double(offset)
                precondition(output.setVolume(0, balance: Double(offset)) && output.isMuted, context)
                precondition(output.setBalance(target) && channels == [1: 0, 2: 0], context)
                let restored = Double(volume % 100 + 1)
                precondition(output.setVolume(restored, balance: target) && !output.isMuted, context)
                let peak = Float32(restored / 100)
                precondition(max(channels[1]!, channels[2]!) == peak, context)
                let difference = Double(channels[2]!) - Double(channels[1]!)
                precondition(abs(difference - Double(peak) * target / 50) < 1e-7, context)
                precondition(output.setBalance(0) && channels == [1: peak, 2: peak], context)
            }
        }
        print("PASS channel-only outputs: 10201 sequences")

        channels = [0: 0.2, 1: 0.3, 2: 0.4]
        pan = 0.5
        let native = AudioOutput(id: kAudioObjectUnknown, channelCount: 2)
        for offset in -50...50 {
            precondition(native.setBalance(Double(offset)))
            precondition(native.setVolume(60, balance: Double(offset)))
            precondition(pan == Float32(offset + 50) / 100 && channels == [0: 0.6, 1: 0.3, 2: 0.4])
        }
        print("PASS native controls: 101 positions")
    }
}
