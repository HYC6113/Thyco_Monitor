//
//  Thyco_MonitorTests.swift
//  Thyco MonitorTests
//
//  Created by Thyco.
//

import AppKit
import Darwin
import Testing
@testable import Thyco_Monitor

@MainActor
@Suite(.serialized)
struct Thyco_MonitorTests {
    @Test func configureReusesPanel() {
        let controller = MonitorPanelController(
            viewModel: SystemMonitorViewModel(isPreview: true),
            statusItemButton: { nil }
        )
        controller.configure()
        let panel = controller.panel
        controller.configure()

        #expect(controller.panel === panel)
        #expect(panel?.frame.size == NSSize(
            width: MonitorPanelLayout.panelWidth,
            height: MonitorPanelLayout.panelHeight
        ))
    }

    @Test func reopeningDuringDismissalIgnoresOldCompletion() async throws {
        let item = NSStatusBar.system.statusItem(withLength: 24)
        let controller = makeController(for: item)
        defer {
            controller.closeImmediately()
            NSStatusBar.system.removeStatusItem(item)
        }

        controller.show()
        let panel = try #require(controller.panel)
        #expect(panel.isVisible)
        controller.close()
        controller.show()
        try await waitUntil { panel.isVisible && panel.alphaValue == 1 }

        #expect(panel.isVisible)
        #expect(panel.alphaValue == 1)
    }

    @Test func immediateCloseInvalidatesPresentationCompletion() async throws {
        let item = NSStatusBar.system.statusItem(withLength: 24)
        let controller = makeController(for: item)
        defer {
            controller.closeImmediately()
            NSStatusBar.system.removeStatusItem(item)
        }

        controller.show()
        let panel = try #require(controller.panel)
        #expect(panel.isVisible)
        controller.closeImmediately()
        try await Task.sleep(for: .milliseconds(350))

        #expect(!panel.isVisible)
        // 如果过期的展开回调把状态写回 visible，这次 show() 会被提前返回。
        controller.show()
        #expect(panel.isVisible)
    }

    @Test func shutdownCancelsPendingSpeedTest() async throws {
        let model = SpeedTestModel()
        model.toggle()
        #expect(model.isRunning)
        // 在主线程让出执行权前取消，测试不发起真实网络请求。
        model.shutdown()
        #expect(!model.isRunning)
        #expect(model.phase == .idle)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .idle)
        #expect(model.failureReason == nil)
    }

    @Test func cpuUsageHandlesIndividualCounterWraparound() {
        var sampler = CPUUsageSampler()
        #expect(sampler.sample(user: 100, system: 200, idle: .max - 5, nice: 0) == 0)
        // idle 回绕后增加 10，忙碌计数增加 30，CPU 应为 75%。
        #expect(sampler.sample(user: 120, system: 210, idle: 4, nice: 0) == 75)
        #expect(sampler.sample(user: 120, system: 210, idle: 4, nice: 0) == 0)
    }

    @Test func cpuUsageHandlesAllCounterWraparound() {
        var sampler = CPUUsageSampler()
        _ = sampler.sample(user: .max - 10, system: .max - 10, idle: .max - 10, nice: .max - 10)
        #expect(sampler.sample(user: 5, system: 5, idle: 5, nice: 5) == 75)
    }

    @Test func failedNetworkReadDoesNotCreateLifetimeThroughputSpike() {
        var sampler = NetworkRateSampler()
        _ = sampler.sample(interfaces: [0: (upload: 1_000_000, download: 2_000_000)], timestamp: 1)
        let live = sampler.sample(interfaces: [0: (upload: 1_000_100, download: 2_000_200)], timestamp: 2)
        #expect(live.upload == 100 && live.download == 200)
        let failed = sampler.sample(interfaces: nil, timestamp: 3)
        #expect(failed.upload == 0 && failed.download == 0)
        let recovered = sampler.sample(interfaces: [0: (upload: 1_000_300, download: 2_000_600)], timestamp: 4)
        #expect(recovered.upload == 0 && recovered.download == 0)
        let next = sampler.sample(interfaces: [0: (upload: 1_000_400, download: 2_000_800)], timestamp: 5)
        #expect(next.upload == 100 && next.download == 200)
    }

    @Test func networkCountersCanResetWithoutUnderflow() {
        var sampler = NetworkRateSampler()
        _ = sampler.sample(interfaces: [0: (upload: 10_000, download: 20_000)], timestamp: 1)
        let reset = sampler.sample(interfaces: [0: (upload: 100, download: 200)], timestamp: 2)
        #expect(reset.upload == 0 && reset.download == 0)
        let next = sampler.sample(interfaces: [0: (upload: 300, download: 600)], timestamp: 4)
        #expect(next.upload == 100 && next.download == 200)
    }

    @Test func kernelNetworkCountersPreserveBytesAcrossFourGiB() throws {
        var sampler = NetworkRateSampler()
        let before = UInt64(UInt32.max) - 100_000_000
        let first = try #require(networkMessage(index: 4, bytes: before).withUnsafeBytes(NetworkInterfaceReader.decode))
        let second = try #require(networkMessage(index: 4, bytes: before + 125_000_000).withUnsafeBytes(NetworkInterfaceReader.decode))
        #expect(second[4]?.download == before + 125_000_000)
        _ = sampler.sample(interfaces: first, timestamp: 1)
        let rate = sampler.sample(interfaces: second, timestamp: 2)
        #expect(rate.upload == 125_000_000 && rate.download == 125_000_000)
    }

    @Test func kernelNetworkParserRejectsTruncatedMessages() {
        let message = networkMessage(index: 4, bytes: 1)
        for length in [1, MemoryLayout<if_msghdr>.size - 1, message.count - 1] {
            #expect(message.prefix(length).withUnsafeBytes(NetworkInterfaceReader.decode) == nil)
        }
    }

    @Test func kernelNetworkParserSkipsAddressMessagesBetweenInterfaces() throws {
        var address = ifa_msghdr()
        address.ifam_msglen = UInt16(MemoryLayout<ifa_msghdr>.stride)
        address.ifam_type = UInt8(RTM_NEWADDR)
        var messages = networkMessage(index: 4, bytes: 100)
        withUnsafeBytes(of: &address) { messages.append(contentsOf: $0) }
        messages.append(networkMessage(index: 5, bytes: 200))
        let counters = try #require(messages.withUnsafeBytes(NetworkInterfaceReader.decode))
        #expect(counters[4]?.download == 100)
        #expect(counters[5]?.download == 200)
    }

    @Test func disappearingNetworkInterfaceDoesNotEraseOtherTraffic() {
        var sampler = NetworkRateSampler()
        _ = sampler.sample(interfaces: [4: (100, 200), 5: (9_000, 9_000)], timestamp: 1)
        let rate = sampler.sample(interfaces: [4: (200, 400), 6: (30_000, 30_000)], timestamp: 2)
        #expect(rate.upload == 100 && rate.download == 200)
    }

    @Test func typeRacingVisibleCharactersMatchOnScreenStream() throws {
        let laneWidth: CGFloat = 500
        let engine = TypeRacingGameEngine()
        engine.prepare(language: .eng)
        engine.configureLaneWidth(laneWidth)
        engine.handleInput(" ")
        // 约 25 秒：滚动距离超过起始位置，最早打过的字符已滚出左缘。
        for frame in 0..<1_500 {
            if frame.isMultiple(of: 25) {
                engine.handleInput(String(engine.streamText[engine.streamIndex]))
            }
            engine.tick(delta: 1.0 / 60.0)
        }
        try #require(engine.phase == .playing)

        let width = TypeRacingGameEngine.charWidth
        let expected = engine.streamText.indices.filter { index in
            let x = laneWidth * 0.68 + CGFloat(index) * width - engine.streamOffset
            return x > -width && x < laneWidth + width * 2
        }
        let visible = engine.visibleCharacters()
        #expect((expected.first ?? 0) > 0)
        #expect(visible.map(\.index) == expected)
        #expect(visible.first { $0.state == .current }?.index == engine.streamIndex)
        let glyphs = engine.visibleGlyphItems()
        #expect(glyphs.map(\.index) == visible.map(\.index))
        #expect(glyphs.map(\.state) == visible.map(\.state))
        #expect(glyphs.map { $0.baseX - engine.streamOffset } == visible.map(\.x))
        let pixelOffset = (engine.streamOffset - engine.streamBaseFraction).rounded(.up)
        for glyph in glyphs {
            let oldSnappedX = (glyph.baseX - engine.streamOffset).rounded(.down)
            #expect(glyph.baseX.rounded(.down) - pixelOffset == oldSnappedX)
        }
    }

    @Test func panelConvergesToLastRequestedVisibilityAfterInterleavedAnimations() async throws {
        // UI 动画成本高，按比例缩放：默认约 10 组，深跑最多 20 组。
        let iterations = min(20, max(4, propertyCaseCount(0x9A9E1) / 10))
        let seed = propertySeed(0x9A9E1)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<iterations {
            let item = NSStatusBar.system.statusItem(withLength: 24)
            let controller = MonitorPanelController(
                viewModel: SystemMonitorViewModel(isPreview: true),
                statusItemButton: { item.button }
            )
            controller.configure()
            defer {
                controller.closeImmediately()
                NSStatusBar.system.removeStatusItem(item)
            }

            var lastWasShow = false
            let operationCount = rng.int(in: 1...6)
            var operations: [String] = []
            for _ in 0..<operationCount {
                switch rng.int(in: 0...4) {
                case 0, 1:
                    controller.show()
                    lastWasShow = true
                    operations.append("show")
                case 2, 3:
                    controller.close()
                    lastWasShow = false
                    operations.append("close")
                default:
                    controller.closeImmediately()
                    lastWasShow = false
                    operations.append("closeImmediately")
                }
            }
            let panel = try #require(controller.panel)
            try await waitUntil {
                panel.isVisible == lastWasShow && (!lastWasShow || panel.alphaValue == 1)
            }

            #expect(panel.isVisible == lastWasShow, "seed=\(seed) iteration=\(iteration) operations=\(operations)")
            if lastWasShow {
                #expect(panel.alphaValue == 1, "seed=\(seed) iteration=\(iteration) operations=\(operations)")
            }

            // 复用同一面板，不允许每次 show 重新创建窗口。
            controller.show()
            try await waitUntil { panel.isVisible && panel.alphaValue == 1 }
            #expect(controller.panel === panel, "seed=\(seed) iteration=\(iteration)")
            controller.closeImmediately()
        }
    }

    /// 动画耗时受测试宿主负载影响，不能固定 sleep 后断言；轮询到目标状态或超时再让断言失败。
    private func waitUntil(timeout: Duration = .seconds(4), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var pollsAfterDeadline = 0
        while !condition() {
            // 深跑时其它 MainActor 属性测试可能长时间占用主线程，第一次 sleep 醒来已超过
            // 实际耗时 deadline，但动画此时才刚开始推进。超时后至少保留 20 次轮询，
            // 给动画一个实际运行窗口；若状态始终不正确，仍会在约 4.4s 后断言失败。
            if ContinuousClock.now >= deadline, pollsAfterDeadline >= 20 { break }
            if ContinuousClock.now >= deadline { pollsAfterDeadline += 1 }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func networkMessage(index: UInt16, bytes: UInt64) -> Data {
        var header = if_msghdr2()
        header.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.stride + MemoryLayout<sockaddr_dl>.stride)
        header.ifm_type = UInt8(RTM_IFINFO2)
        header.ifm_index = index
        header.ifm_data.ifi_ibytes = bytes
        header.ifm_data.ifi_obytes = bytes
        var address = sockaddr_dl()
        address.sdl_family = UInt8(AF_LINK)
        address.sdl_nlen = 3
        address.sdl_data.0 = CChar(UInt8(ascii: "e"))
        address.sdl_data.1 = CChar(UInt8(ascii: "n"))
        address.sdl_data.2 = CChar(UInt8(ascii: "0"))
        var data = withUnsafeBytes(of: &header) { Data($0) }
        withUnsafeBytes(of: &address) { data.append(contentsOf: $0) }
        return data
    }

    private func makeController(for item: NSStatusItem) -> MonitorPanelController {
        let controller = MonitorPanelController(
            viewModel: SystemMonitorViewModel(isPreview: true),
            statusItemButton: { item.button }
        )
        controller.configure()
        return controller
    }
}

@Suite
struct AudioDeviceLabelerTests {
    @Test func uniqueDeviceKeepsItsName() {
        let labels = AudioDeviceLabeler.labels(for: [
            AudioDevice(id: 1, name: "MacBook Pro Speakers", uid: "spk", transport: .builtIn, manufacturer: "Apple Inc.")
        ], language: .eng)

        #expect(labels.map(\.name) == ["MacBook Pro Speakers"])
        #expect(labels.map(\.qualifier) == [nil])
    }

    @Test func duplicateNamesUseTheShortestDistinction() {
        let labels = AudioDeviceLabeler.labels(for: [
            AudioDevice(id: 1, name: "USB Audio Device", uid: "b", transport: .usb, manufacturer: "Focusrite Audio Engineering", model: "Scarlett 2i2"),
            AudioDevice(id: 2, name: "USB Audio Device", uid: "a", transport: .usb, manufacturer: "Generic", model: "USB Audio Device"),
            AudioDevice(id: 3, name: "Headphones", uid: "bt", transport: .bluetooth, manufacturer: "Apple Inc."),
            AudioDevice(id: 4, name: "Headphones", uid: "usb", transport: .usb, manufacturer: "Sony Corporation"),
            AudioDevice(id: 5, name: "Display", uid: "h2", transport: .hdmi, manufacturer: "LG Electronics", model: "UltraFine"),
            AudioDevice(id: 6, name: "Display", uid: "h1", transport: .hdmi, manufacturer: "LG Electronics", model: "UltraFine"),
            AudioDevice(id: 7, name: "Display", uid: "dp", transport: .displayPort, manufacturer: "LG Electronics", model: "UltraFine"),
            AudioDevice(id: 8, name: "Mic", uid: "m2", transport: .usb, manufacturer: "Focusrite", model: "Scarlett 2i2"),
            AudioDevice(id: 9, name: "Mic", uid: "m1", transport: .usb, manufacturer: "Focusrite", model: "Scarlett Solo")
        ], language: .eng)

        #expect(labels.map(\.qualifier) == [
            "Focusrite",
            "Generic",
            "Bluetooth",
            "USB",
            "HDMI · 2",
            "HDMI · 1",
            "DisplayPort",
            "Scarlett 2i2",
            "Scarlett Solo"
        ])
    }

    @Test func duplicateNamesIgnoreCaseAndFollowLanguage() {
        let labels = AudioDeviceLabeler.labels(for: [
            AudioDevice(id: 1, name: "AirPods", uid: "z", transport: .bluetooth, manufacturer: "Apple"),
            AudioDevice(id: 2, name: " airpods ", uid: "a", transport: .bluetooth, manufacturer: "Apple")
        ], language: .chs)

        #expect(labels.map(\.name) == ["AirPods", "airpods"])
        #expect(labels.map(\.qualifier) == ["蓝牙 · 2", "蓝牙 · 1"])
        #expect(labels.map(\.accessibilityText) == ["AirPods · 蓝牙 · 2", "airpods · 蓝牙 · 1"])
    }
}

@Suite
struct TypeRacingCharacterTests {
    @Test func streamDrawsLettersDigitsAndEnglishPunctuation() {
        let charset = TypeRacingTextFactory.charset
        #expect(Set(charset).count == charset.count)
        #expect(Set(charset) == Set(TypeRacingTextFactory.letters + TypeRacingTextFactory.digits + TypeRacingTextFactory.punctuation))
        #expect(charset.contains("a"))
        #expect(charset.contains("A"))
        #expect(charset.contains("7"))
        #expect(charset.contains("!"))
        #expect(charset.contains("\""))
        #expect(charset.contains("\\"))
        #expect(!charset.contains(" "))

        let sample = TypeRacingTextFactory.appendChunk()
        #expect(sample.allSatisfy { charset.contains($0) })
    }

    @Test func inputKeepsLetterCaseAndFoldsFullwidthPunctuation() {
        #expect(TypeRacingTextFactory.normalizedInput("A") == "A")
        #expect(TypeRacingTextFactory.normalizedInput("a") == "a")
        #expect(TypeRacingTextFactory.normalizedInput("Ａ") == "A")
        #expect(TypeRacingTextFactory.normalizedInput("ａ") == "a")
        #expect(TypeRacingTextFactory.normalizedInput("7") == "7")
        #expect(TypeRacingTextFactory.normalizedInput("!") == "!")
        #expect(TypeRacingTextFactory.normalizedInput("１") == "1")
        #expect(TypeRacingTextFactory.normalizedInput("！") == "!")
        #expect(TypeRacingTextFactory.normalizedInput("“") == "\"")
        #expect(TypeRacingTextFactory.isTypingCharacter("A"))
        #expect(TypeRacingTextFactory.isTypingCharacter("a"))
        #expect(TypeRacingTextFactory.isTypingCharacter("!"))
        #expect(!TypeRacingTextFactory.isTypingCharacter(" "))
    }

    @Test func physicalKeysProduceDigitsAndShiftedPunctuation() {
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x12)) == "1")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x12, shift: true)) == "!")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x1D)) == "0")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x1D, shift: true)) == ")")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x27, shift: true)) == "\"")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x32)) == "`")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x32, shift: true)) == "~")
        #expect(TypeRacingKeyInput.normalizedGameCharacter(from: keyEvent(0x00)) == "a")
        #expect(TypeRacingKeyInput.normalizedGameCharacter(from: keyEvent(0x00, shift: true)) == "A")
        #expect(TypeRacingKeyInput.normalizedGameCharacter(from: keyEvent(0x00, capsLock: true)) == "A")
        #expect(TypeRacingKeyInput.normalizedGameCharacter(from: keyEvent(0x00, shift: true, capsLock: true)) == "a")
        #expect(TypeRacingKeyInput.character(from: keyEvent(0x12, shift: true, capsLock: true)) == "!")
        #expect(TypeRacingKeyInput.isShortcutEvent(keyEvent(0x0D, command: true)))
        #expect(TypeRacingKeyInput.isShortcutEvent(keyEvent(0x00, control: true)))
        #expect(!TypeRacingKeyInput.isShortcutEvent(keyEvent(0x0D)))
    }

    private func keyEvent(
        _ keyCode: UInt16,
        shift: Bool = false,
        capsLock: Bool = false,
        command: Bool = false,
        control: Bool = false
    ) -> NSEvent {
        var flags = NSEvent.ModifierFlags()
        if shift { flags.insert(.shift) }
        if capsLock { flags.insert(.capsLock) }
        if command { flags.insert(.command) }
        if control { flags.insert(.control) }
        return NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}
