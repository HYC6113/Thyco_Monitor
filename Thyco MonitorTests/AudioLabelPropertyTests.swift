import CoreAudio
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：同名音频设备可区分。
@MainActor
@Suite(.serialized)
struct AudioLabelPropertyTests {
    @Test func duplicateDeviceLabelsAreStableAndDistinguishable() async {
        let seed = propertySeed(0xA0D10)
        let count = propertyCaseCount(0xA0D10)
        var rng = SeededGenerator(seed: seed)
        let names = ["AirPods", "AirPods ", "airpods", "USB Audio Device", "USB Audio Device ", "Display", "Headphones"]
        let transports: [AudioDeviceTransport] = [.builtIn, .usb, .bluetooth, .hdmi, .displayPort, .unknown, .aggregate, .virtual, .pci]
        let manufacturers = ["Apple Inc.", "Focusrite Audio Engineering", "Generic", "LG Electronics", " ", "Apple"]
        let models = ["", "Scarlett 2i2", "Scarlett Solo", "USB Audio Device", "UltraFine", "AirPods", "Display"]

        for iteration in 0..<count {
            await Task.yield()
            let devices = (0..<rng.int(in: 1...12)).map { index in
                AudioDevice(
                    id: AudioDeviceID(index + 1),
                    name: rng.element(of: names),
                    uid: "uid-\(rng.int(in: 0...5))",
                    transport: rng.element(of: transports),
                    manufacturer: rng.element(of: manufacturers),
                    model: rng.element(of: models)
                )
            }
            let grouping = Dictionary(grouping: devices, by: \.groupingName)

            for language in AppLanguage.allCases {
                let labels = AudioDeviceLabeler.labels(for: devices, language: language)
                #expect(labels.count == devices.count, "seed=\(seed) iteration=\(iteration)")
                #expect(labels.map(\.id) == devices.map(\.id), "seed=\(seed) iteration=\(iteration)")
                #expect(labels.map(\.name) == devices.map(\.displayName), "seed=\(seed) iteration=\(iteration)")
                #expect(
                    AudioDeviceLabeler.labels(for: devices, language: language) == labels,
                    "seed=\(seed) iteration=\(iteration) nondeterministic"
                )

                // 同一批设备重新枚举时，序号应跟随 UID / ID，不跟随列表下标。
                let reordered = AudioDeviceLabeler.labels(for: devices.shuffled(using: &rng), language: language)
                #expect(Set(reordered) == Set(labels), "seed=\(seed) iteration=\(iteration) language=\(language)")

                for (index, device) in devices.enumerated() {
                    let label = labels[index]
                    if grouping[device.groupingName]?.count == 1 {
                        #expect(label.qualifier == nil, "seed=\(seed) iteration=\(iteration) unique device got qualifier")
                    } else {
                        #expect(label.qualifier?.isEmpty == false, "seed=\(seed) iteration=\(iteration) duplicate device lacks qualifier")
                    }
                    #expect(!label.accessibilityText.isEmpty, "seed=\(seed) iteration=\(iteration)")
                    #expect(label.accessibilityText.contains(label.name), "seed=\(seed) iteration=\(iteration)")
                }

                for (name, siblings) in grouping where siblings.count > 1 {
                    let siblingIDs = Set(siblings.map(\.id))
                    let texts = labels.filter { siblingIDs.contains($0.id) }.map(\.accessibilityText)
                    #expect(texts.count == siblings.count, "seed=\(seed) iteration=\(iteration) name=\(name)")
                    #expect(Set(texts).count == texts.count, "seed=\(seed) iteration=\(iteration) name=\(name) labels=\(texts)")
                }
            }
        }
    }

    @Test(arguments: [SoundDeviceKind.input, .output])
    func deviceMenuTracksHotPlug(_ kind: SoundDeviceKind) {
        let model = SystemMonitorViewModel(isPreview: true)
        let devices = [AudioDevice(id: 1, name: "Audio"), AudioDevice(id: 2, name: "Audio")]
        let selected = kind == .input ? \SystemMonitorViewModel.inputDevices : \.outputDevices
        let other = kind == .input ? \SystemMonitorViewModel.outputDevices : \.inputDevices

        model[keyPath: selected] = devices
        model[keyPath: other] = devices
        model.toggleMenu(.device(kind))
        model[keyPath: other] = []
        model[keyPath: selected].removeLast()
        #expect(model.activeMenu == .device(kind))

        model[keyPath: selected].removeLast()
        #expect(model.activeMenu == nil)
        model[keyPath: selected] = devices
        #expect(model.activeMenu == nil)
    }

    @Test func menuReflectsLanguageAndDeviceChanges() {
        let model = SystemMonitorViewModel(isPreview: true)
        let builtIn = AudioDevice(id: 1, name: "Audio", transport: .builtIn)
        let usb = AudioDevice(id: 2, name: "Audio", transport: .usb)
        model.outputDevices = [builtIn, usb]
        model.inputDevices = [usb, builtIn]
        #expect(model.outputLabels.map(\.qualifier) == ["内建", "USB"])
        model.appLanguage = .eng
        #expect(model.outputLabels.map(\.qualifier) == ["Built-in", "USB"])
        #expect(model.inputLabels.map(\.qualifier) == ["USB", "Built-in"])
        model.outputDevices = [usb]
        model.inputDevices = []
        #expect(model.outputLabels == [AudioDeviceLabel(id: 2, name: "Audio", qualifier: nil)])
        #expect(model.inputLabels.isEmpty)
    }
}
