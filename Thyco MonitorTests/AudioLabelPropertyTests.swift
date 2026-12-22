import CoreAudio
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：同名音频设备可区分。
@MainActor
@Suite(.serialized)
struct AudioLabelPropertyTests {
    @Test func duplicateDeviceLabelsAreStableAndDistinguishable() {
        let seed = propertySeed(0xA0D10)
        let count = propertyCaseCount(0xA0D10)
        var rng = SeededGenerator(seed: seed)
        let names = ["AirPods", "AirPods ", "airpods", "USB Audio Device", "USB Audio Device ", "Display", "Headphones"]
        let transports: [AudioDeviceTransport] = [.builtIn, .usb, .bluetooth, .hdmi, .displayPort, .unknown, .aggregate, .virtual, .pci]
        let manufacturers = ["Apple Inc.", "Focusrite Audio Engineering", "Generic", "LG Electronics", " ", "Apple"]
        let models = ["", "Scarlett 2i2", "Scarlett Solo", "USB Audio Device", "UltraFine", "AirPods", "Display"]

        for iteration in 0..<count {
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


}
