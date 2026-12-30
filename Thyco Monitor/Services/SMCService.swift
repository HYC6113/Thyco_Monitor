import Foundation
import IOKit

/// 一次打开的连接拥有自己的 Mach 端口，最后一个引用释放时恰好关闭一次。
nonisolated protocol SMCConnection: AnyObject, Sendable {
    func call(input: inout SMCKeyData, output: inout SMCKeyData) -> Bool
}

private nonisolated final class AppleSMCConnection: SMCConnection {
    private let port: io_connect_t

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var opened: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &opened) == KERN_SUCCESS else { return nil }
        port = opened
    }

    deinit { IOServiceClose(port) }

    func call(input: inout SMCKeyData, output: inout SMCKeyData) -> Bool {
        let size = MemoryLayout<SMCKeyData>.stride
        var received = size
        return IOConnectCallStructMethod(port, 2, &input, size, &output, &received) == KERN_SUCCESS
            && received >= MemoryLayout<SMCKeyData>.size
    }
}

/// SMC 读取服务（参考 macstate / iStat Menus 同类实现：AppleSMC + 数据类型解析）
nonisolated final class SMCService: @unchecked Sendable {
    static let shared = SMCService { AppleSMCConnection() }

    /// Intel 与 Apple Silicon 的 CPU 温度键，按优先级依次探测
    private static let temperatureKeys = ["TC0P", "TC0D", "TC0E", "TC0F", "Tp09", "Tp0T", "Tp01", "Tp05"]

    private let lock = NSLock()
    private let open: @Sendable () -> (any SMCConnection)?
    private var connection: (any SMCConnection)?
    private var validTemperatureKey: String?
    private var cachedFanCount: Int?

    // 同一连接只缓存传感器格式。读数始终实时获取，读取失败则重新探测该键。
    private var formats: [UInt32: SMCKeyDataKeyInfo] = [:]

    init(open: @escaping @Sendable () -> (any SMCConnection)?) {
        self.open = open
    }

    /// 每项采样最多打开一次连接。失败后交给下一项采样重试，避免对每个候选键分别重连。
    private func withConnection<T>(_ sample: () -> T?) -> T? {
        lock.withLock {
            if connection == nil { connection = open() }
            guard connection != nil else { return nil }
            return sample()
        }
    }

    func cpuTemperatureCelsius() -> Double? {
        withConnection {
            if let key = validTemperatureKey, let value = plausibleTemperature(forKey: key) { return value }
            for key in Self.temperatureKeys where key != validTemperatureKey {
                if let value = plausibleTemperature(forKey: key) {
                    validTemperatureKey = key
                    return value
                }
            }
            return nil
        }
    }

    func primaryFanRPM() -> Int? {
        withConnection {
            var maxRPM: Int?
            for index in 0..<fanCount() {
                if let value = readNumericValue(forKey: "F\(index)Ac"),
                   let rpm = Int(exactly: value.rounded()), rpm >= 0 {
                    maxRPM = max(maxRPM ?? 0, rpm)
                }
            }
            return maxRPM
        }
    }

    func dcInPower() -> Double? {
        withConnection {
            if let pdtr = readNumericValue(forKey: "PDTR"), pdtr > 0 { return pdtr }
            if let v = readNumericValue(forKey: "VD0R"), let i = readNumericValue(forKey: "ID0R"), v > 0, i > 0 {
                return v * i
            }
            return nil
        }
    }

    private func plausibleTemperature(forKey key: String) -> Double? {
        guard let value = readNumericValue(forKey: key), value > 0, value < 150 else { return nil }
        return value
    }

    private func fanCount() -> Int {
        if let cached = cachedFanCount { return cached }
        // 只缓存成功读取的 FNum；读取失败时下次采样继续重试。
        // F0Ac...F9Ac 使用一位十进制编号，超过部分无法编码成四字节键。
        guard let value = readNumericValue(forKey: "FNum"), let reported = UInt8(exactly: value) else { return 0 }
        let count = min(10, Int(reported))
        cachedFanCount = count
        return count
    }

    private func readNumericValue(forKey key: String) -> Double? {
        guard connection != nil, let encodedKey = encodeSMCKey(key) else { return nil }

        var input = SMCKeyData()
        var output = SMCKeyData()

        input.key = encodedKey
        let keyInfo: SMCKeyDataKeyInfo
        if let cached = formats[encodedKey] {
            keyInfo = cached
        } else {
            input.data8 = SMCCommand.readKeyInfo.rawValue
            guard callSMC(input: &input, output: &output), (1...32).contains(output.keyInfo.dataSize) else {
                return nil
            }
            keyInfo = output.keyInfo
            formats[encodedKey] = keyInfo
        }

        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = SMCCommand.readBytes.rawValue
        guard callSMC(input: &input, output: &output) else {
            formats[encodedKey] = nil
            return nil
        }

        return withUnsafeBytes(of: output.bytes) { bytes in
            parseNumericValue(bytes: bytes, count: Int(keyInfo.dataSize), dataType: keyInfo.dataType)
        }
    }

    private func callSMC(input: inout SMCKeyData, output: inout SMCKeyData) -> Bool {
        // 传输失败使整条连接失效。单个键不存在只影响该键，其他传感器继续使用现有连接。
        guard connection?.call(input: &input, output: &output) == true else {
            connection = nil
            validTemperatureKey = nil
            cachedFanCount = nil
            formats.removeAll()
            return false
        }
        return output.result == 0
    }

    private func parseNumericValue(
        bytes: UnsafeRawBufferPointer,
        count: Int,
        dataType: UInt32
    ) -> Double? {
        guard count > 0 else { return nil }

        func bigEndianUInt16() -> UInt16? {
            guard count >= 2 else { return nil }
            return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        }

        switch dataType {
        case SMCDataType.sp78:
            return bigEndianUInt16().map { Double(Int16(bitPattern: $0)) / 256.0 }
        case SMCDataType.fpe2:
            return bigEndianUInt16().map { Double($0) / 4.0 }
        case SMCDataType.flt:
            guard count >= 4 else { return nil }
            let value = bytes.loadUnaligned(fromByteOffset: 0, as: Float.self)
            return value.isFinite ? Double(value) : nil
        case SMCDataType.ui8:
            return Double(bytes[0])
        case SMCDataType.ui16:
            return bigEndianUInt16().map(Double.init)
        case SMCDataType.ui32:
            guard count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            return Double(raw)
        case SMCDataType.si8:
            return Double(Int8(bitPattern: bytes[0]))
        case SMCDataType.si16:
            return bigEndianUInt16().map { Double(Int16(bitPattern: $0)) }
        default:
            // 未知类型按 sp78 猜测，仅在结果落在合理温度区间时采信
            guard let raw = bigEndianUInt16() else { return nil }
            let temperature = Double(raw) / 256.0
            return (temperature > 0 && temperature < 150) ? temperature : nil
        }
    }

    private func encodeSMCKey(_ key: String) -> UInt32? {
        guard key.utf8.count == 4 else { return nil }
        return key.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

private enum SMCCommand: UInt8 {
    case readBytes = 5
    case readKeyInfo = 9
}

/// SMC 数据类型的 FourCharCode；直接比对整数，避免每次读取都解码成字符串。
private enum SMCDataType {
    static let sp78: UInt32 = 0x7370_3738 // "sp78"
    static let fpe2: UInt32 = 0x6670_6532 // "fpe2"
    static let flt: UInt32 = 0x666C_7420  // "flt "
    static let ui8: UInt32 = 0x7569_3820  // "ui8 "
    static let ui16: UInt32 = 0x7569_3136 // "ui16"
    static let ui32: UInt32 = 0x7569_3332 // "ui32"
    static let si8: UInt32 = 0x7369_3820  // "si8 "
    static let si16: UInt32 = 0x7369_3136 // "si16"
}

private nonisolated struct SMCKeyDataVers: Sendable {
    var major: CUnsignedChar = 0
    var minor: CUnsignedChar = 0
    var build: CUnsignedChar = 0
    var reserved: CUnsignedChar = 0
    var release: CUnsignedShort = 0
}

private nonisolated struct SMCKeyDataPLimitData: Sendable {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

nonisolated struct SMCKeyDataKeyInfo: Sendable {
    var dataSize: IOByteCount32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

nonisolated struct SMCKeyData: Sendable {
    var key: UInt32 = 0
    private var vers: SMCKeyDataVers = SMCKeyDataVers()
    private var pLimitData: SMCKeyDataPLimitData = SMCKeyDataPLimitData()
    var keyInfo: SMCKeyDataKeyInfo = SMCKeyDataKeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}
