import CoreAudio
import Foundation

/// CoreAudio 传输类型。只在同名设备需要区分时显示给用户。
nonisolated enum AudioDeviceTransport: Hashable {
    case builtIn, aggregate, virtual, pci, usb, fireWire, bluetooth, bluetoothLE
    case hdmi, displayPort, airPlay, avb, thunderbolt, continuityWired, continuityWireless
    case remoteScreen, remoteStreaming, unknown

    init(coreAudioValue: UInt32) {
        switch coreAudioValue {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        case kAudioDeviceTransportTypePCI: self = .pci
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeFireWire: self = .fireWire
        case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeAVB: self = .avb
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypeContinuityCaptureWired: self = .continuityWired
        case kAudioDeviceTransportTypeContinuityCaptureWireless: self = .continuityWireless
        case kAudioDeviceTransportTypeRemoteScreen: self = .remoteScreen
        case kAudioDeviceTransportTypeRemoteStreaming: self = .remoteStreaming
        default: self = .unknown
        }
    }

    @MainActor func localizedName(language: AppLanguage) -> String? {
        switch self {
        case .builtIn: language == .chs ? "内建" : "Built-in"
        case .aggregate: language == .chs ? "聚合" : "Aggregate"
        case .virtual: language == .chs ? "虚拟" : "Virtual"
        case .pci: "PCI"
        case .usb: "USB"
        case .fireWire: "FireWire"
        case .bluetooth: language == .chs ? "蓝牙" : "Bluetooth"
        case .bluetoothLE: language == .chs ? "蓝牙 LE" : "Bluetooth LE"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .airPlay: language == .chs ? "隔空播放" : "AirPlay"
        case .avb: "AVB"
        case .thunderbolt: language == .chs ? "雷雳" : "Thunderbolt"
        case .continuityWired: language == .chs ? "连续互通（有线）" : "Continuity (Wired)"
        case .continuityWireless: language == .chs ? "连续互通（无线）" : "Continuity (Wireless)"
        case .remoteScreen: language == .chs ? "屏幕共享" : "Screen Share"
        case .remoteStreaming: language == .chs ? "远程串流" : "Remote Stream"
        case .unknown: nil
        }
    }
}

/// 面板上的一条设备标题。`qualifier` 只在同名设备之间出现。
struct AudioDeviceLabel: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    fileprivate(set) var qualifier: String?

    var accessibilityText: String {
        guard let qualifier, !qualifier.isEmpty else { return name }
        return "\(name) · \(qualifier)"
    }
}

enum AudioDeviceLabeler {
    /// 名称唯一时不附加说明。同名时按传输类型、厂牌、型号的顺序取最短的区分信息；
    /// 仍然相同则按 UID 编一个稳定序号，避免列表行和点击目标叠在一起。
    static func labels(for devices: [AudioDevice], language: AppLanguage) -> [AudioDeviceLabel] {
        let groups = Dictionary(grouping: devices.indices) { devices[$0].groupingName }
        var labels = devices.map { AudioDeviceLabel(id: $0.id, name: $0.displayName, qualifier: nil) }
        for indices in groups.values where indices.count > 1 {
            let group = indices.map { devices[$0] }
            let qualifiers = qualifiers(for: group, language: language)
            for (index, qualifier) in zip(indices, qualifiers) {
                labels[index].qualifier = qualifier
            }
        }
        return labels
    }

    private static func qualifiers(for group: [AudioDevice], language: AppLanguage) -> [String] {
        let paths = group.map { tokens(for: $0, language: language) }
        let ordered = group.indices.sorted {
            let order = group[$0].uid.localizedStandardCompare(group[$1].uid)
            return order == .orderedSame ? group[$0].id < group[$1].id : order == .orderedAscending
        }

        // 每条路径只解析一次，统计每个前缀出现的次数，避免逐台重算同组所有设备。
        var counts: [ArraySlice<String>: Int] = [:]
        for path in paths {
            for i in path.indices { counts[path[...i], default: 0] += 1 }
        }
        var ordinals: [[String]: Int] = [:]
        var result = Array(repeating: "", count: group.count)
        for i in ordered {
            let path = paths[i]
            if let unique = path.indices.first(where: { counts[path[...$0]] == 1 }) {
                result[i] = path[unique]
            } else {
                ordinals[path, default: 0] += 1
                let number = String(ordinals[path, default: 0])
                result[i] = path.first.map { "\($0) · \(number)" } ?? number
            }
        }

        // 不同路径可能选出同一短词。按稳定顺序优先使用全路径，再退到序号。
        var used = Set(result)
        guard used.count != result.count else { return result }
        let duplicates = Dictionary(grouping: result.indices, by: { result[$0] }).filter { $0.value.count > 1 }
        let collisions = ordered.filter { duplicates[result[$0]] != nil }
        for (position, i) in collisions.enumerated() {
            let number = String(position + 1)
            let path = paths[i].joined(separator: " · ")
            let candidates = path.isEmpty ? [number] : [path, "\(path) · \(number)", number]
            if let pick = candidates.first(where: { !used.contains($0) }) {
                result[i] = pick
            } else {
                var suffix = 1
                while used.contains("\(number) · \(suffix)") { suffix += 1 }
                result[i] = "\(number) · \(suffix)"
            }
            used.insert(result[i])
        }
        return result
    }

    private static func tokens(for device: AudioDevice, language: AppLanguage) -> [String] {
        let brand = brand(for: device)
        return [device.transport.localizedName(language: language), brand, shortModel(for: device, brand: brand)]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static let corporateSuffixes: Set<String> = [
        "inc", "incorporated", "corp", "corporation", "ltd", "limited", "llc",
        "gmbh", "co", "company", "ag", "sa", "bv", "plc", "kk"
    ]

    private static let genericBrandWords: Set<String> = [
        "audio", "electronics", "electronic", "technology", "technologies",
        "systems", "system", "semiconductor", "computer", "computers",
        "digital", "international", "electric"
    ]

    private static func brand(for device: AudioDevice) -> String {
        let raw = device.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }

        let tokens = raw
            .split { $0.isWhitespace || $0 == "," }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty && !corporateSuffixes.contains($0.lowercased()) }
        guard let first = tokens.first else { return "" }

        let candidate: String
        if tokens.count >= 2, !genericBrandWords.contains(tokens[1].lowercased()) {
            let two = "\(first) \(tokens[1])"
            candidate = two.count <= 18 ? two : first
        } else {
            candidate = first
        }

        guard candidate.count <= 18 else { return "" }
        let name = device.displayName
        if candidate.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return ""
        }
        if name.range(of: candidate, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return ""
        }
        return candidate
    }

    private static func shortModel(for device: AudioDevice, brand: String) -> String {
        var model = device.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return "" }

        if !brand.isEmpty {
            let prefix = brand + " "
            if model.lowercased().hasPrefix(prefix.lowercased()) {
                model = String(model.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        guard !model.isEmpty, model.count <= 22 else { return "" }
        let name = device.displayName
        if model.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return ""
        }
        if !brand.isEmpty,
           model.compare(brand, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return ""
        }
        if name.range(of: model, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return ""
        }
        return model
    }
}

extension AudioDevice {
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? name : trimmed
    }

    var groupingName: String {
        displayName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
