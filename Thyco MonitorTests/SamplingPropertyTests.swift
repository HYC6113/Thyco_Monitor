import Darwin
import Foundation
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：CPU 计数器回绕、网络差分/解析、内存下溢。
@Suite(.serialized)
struct SamplingPropertyTests {
    // MARK: - CPU counter wraparound (v1.8.1)

    @Test func cpuUsageMatchesWrappingReference() {
        let seed = propertySeed(0xC0FFEE)
        let count = propertyCaseCount(0xC0FFEE)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            let previous = randomCPUTicks(&rng)
            let current = randomCPUTicks(&rng)

            var sampler = CPUUsageSampler()
            let baseline = sampler.sample(
                user: previous.user,
                system: previous.system,
                idle: previous.idle,
                nice: previous.nice
            )
            let usage = sampler.sample(
                user: current.user,
                system: current.system,
                idle: current.idle,
                nice: current.nice
            )

            // 用有符号整数和模运算作独立参照，先算忙碌时间，避免重复被测的 &- 和 1 - idle / total。
            func delta(_ after: UInt32, _ before: UInt32) -> Int64 {
                let modulus: Int64 = 1 << 32
                return (Int64(after) - Int64(before) + modulus) % modulus
            }
            let busy = delta(current.user, previous.user) + delta(current.system, previous.system)
                + delta(current.nice, previous.nice)
            let total = busy + delta(current.idle, previous.idle)
            let expected = total == 0 ? 0 : Double(100 * busy) / Double(total)

            #expect(baseline == 0, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.isFinite && (0...100).contains(usage), "seed=\(seed) iteration=\(iteration) usage=\(usage)")
            #expect(
                abs(usage - expected) < 1e-9,
                "seed=\(seed) iteration=\(iteration) previous=\(previous) current=\(current) usage=\(usage) expected=\(expected)"
            )
            // 相同计数不能再贡献使用率。
            let repeated = sampler.sample(
                user: current.user,
                system: current.system,
                idle: current.idle,
                nice: current.nice
            )
            #expect(repeated == 0, "seed=\(seed) iteration=\(iteration)")
        }
    }

    // MARK: - Network per-interface accounting (v1.7.0 / v1.8.1)

    @Test func networkRateMatchesIndependentPerInterfaceModel() {
        let seed = propertySeed(0x4E4554)
        let count = propertyCaseCount(0x4E4554)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<count {
            var sampler = NetworkRateSampler()
            var oracle = NetworkRateOracle()
            var timestamp = 0.0

            for step in 0..<12 {
                timestamp += rng.chance(0.12) ? rng.double(in: -0.5...0) : rng.double(in: 0.05...4)
                let interfaces: NetworkInterfaceCounters? = rng.chance(0.15)
                    ? nil
                    : randomInterfaces(&rng)

                let actual = sampler.sample(interfaces: interfaces, timestamp: timestamp)
                let expected = oracle.sample(interfaces: interfaces, timestamp: timestamp)

                #expect(actual.upload.isFinite && actual.upload >= 0, "seed=\(seed) iteration=\(iteration) step=\(step)")
                #expect(actual.download.isFinite && actual.download >= 0, "seed=\(seed) iteration=\(iteration) step=\(step)")
                #expect(
                    abs(actual.upload - expected.upload) <= max(1e-9, expected.upload * 1e-12),
                    "seed=\(seed) iteration=\(iteration) step=\(step) upload actual=\(actual.upload) expected=\(expected.upload)"
                )
                #expect(
                    abs(actual.download - expected.download) <= max(1e-9, expected.download * 1e-12),
                    "seed=\(seed) iteration=\(iteration) step=\(step) download actual=\(actual.download) expected=\(expected.download)"
                )
            }
        }
    }

    @Test func interfaceCounterResetAndFailureNeverCreatesSpike() {
        let seed = propertySeed(0x5245534554)
        let count = propertyCaseCount(0x5245534554)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            var sampler = NetworkRateSampler()
            let oldUpload = UInt64(rng.int(in: 100...1_000_000_000))
            let oldDownload = UInt64(rng.int(in: 100...1_000_000_000))
            _ = sampler.sample(
                interfaces: [1: (upload: oldUpload, download: oldDownload)],
                timestamp: 10
            )

            let nextUpload = oldUpload &+ 1_000
            let nextDownload = oldDownload &+ 2_000
            var expectedUpload = 1_000.0
            var expectedDownload = 2_000.0

            // 失败读或计数器回退：都不能产生负值/回绕尖峰。
            if rng.bool() {
                let failed = sampler.sample(interfaces: nil, timestamp: 11)
                #expect(failed.upload == 0 && failed.download == 0, "seed=\(seed) iteration=\(iteration)")
                let rebaseline = sampler.sample(
                    interfaces: [1: (upload: oldUpload, download: oldDownload)],
                    timestamp: 12
                )
                #expect(rebaseline.upload == 0 && rebaseline.download == 0, "seed=\(seed) iteration=\(iteration)")
                let next = sampler.sample(
                    interfaces: [1: (upload: nextUpload, download: nextDownload)],
                    timestamp: 13
                )
                #expect(abs(next.upload - expectedUpload) < 0.001, "seed=\(seed) iteration=\(iteration)")
                #expect(abs(next.download - expectedDownload) < 0.001, "seed=\(seed) iteration=\(iteration)")
            } else {
                let resetUpload: UInt64 = oldUpload >= 5 ? oldUpload - 5 : 0
                let resetDownload: UInt64 = oldDownload >= 7 ? oldDownload - 7 : 0
                let reset = sampler.sample(
                    interfaces: [1: (upload: resetUpload, download: resetDownload)],
                    timestamp: 11
                )
                #expect(reset.upload == 0 && reset.download == 0, "seed=\(seed) iteration=\(iteration)")
                expectedUpload = Double(nextUpload - resetUpload)
                expectedDownload = Double(nextDownload - resetDownload)
                let next = sampler.sample(
                    interfaces: [1: (upload: nextUpload, download: nextDownload)],
                    timestamp: 12
                )
                #expect(abs(next.upload - expectedUpload) < 0.001, "seed=\(seed) iteration=\(iteration)")
                #expect(abs(next.download - expectedDownload) < 0.001, "seed=\(seed) iteration=\(iteration)")
            }
        }
    }

    // MARK: - NET_RT_IFLIST2 parser (v1.7.0 / v1.8.1)

    @Test func networkParserRoundTripsGeneratedMessagesAndRejectsEveryProperPrefix() throws {
        let seed = propertySeed(0x1F11_57)
        let count = propertyCaseCount(0x1F11_57)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<count {
            let messageCount = rng.int(in: 0...6)
            var data = Data()
            var expected: NetworkInterfaceCounters = [:]
            var usedIndices = Set<UInt16>()

            for _ in 0..<messageCount {
                if rng.chance(0.3) {
                    data.append(randomAddressMessage(&rng))
                }
                var index = UInt16(rng.int(in: 1...20_000))
                while usedIndices.contains(index) { index = UInt16((Int(index) % 20_000) + 1) }
                usedIndices.insert(index)
                let name = rng.element(of: ["en0", "en1", "en12", "utun0", "bridge0", "awdl0"])
                let upload = rng.uint64Value()
                let download = rng.uint64Value()
                let extra = rng.int(in: 0...10)
                data.append(makeInterfaceMessage(
                    index: index,
                    name: name,
                    upload: upload,
                    download: download,
                    extra: extra
                ))
                if name.hasPrefix("en") {
                    expected[UInt32(index)] = (upload: upload, download: download)
                }
            }

            let decoded = try #require(
                data.withUnsafeBytes(NetworkInterfaceReader.decode),
                "seed=\(seed) iteration=\(iteration) dataCount=\(data.count)"
            )
            #expect(decoded.count == expected.count, "seed=\(seed) iteration=\(iteration)")
            for (index, value) in expected {
                #expect(decoded[index]?.upload == value.upload, "seed=\(seed) iteration=\(iteration) index=\(index)")
                #expect(decoded[index]?.download == value.download, "seed=\(seed) iteration=\(iteration) index=\(index)")
            }

            // 构造一条独立合法消息，验证每一个真前缀都被拒绝。
            let single = makeInterfaceMessage(
                index: 4,
                name: "en0",
                upload: rng.uint64Value(),
                download: rng.uint64Value(),
                extra: 0
            )
            #expect(single.withUnsafeBytes(NetworkInterfaceReader.decode)?.isEmpty == false, "seed=\(seed) iteration=\(iteration)")
            for prefixLength in 1..<single.count {
                #expect(
                    Data(single.prefix(prefixLength)).withUnsafeBytes(NetworkInterfaceReader.decode) == nil,
                    "seed=\(seed) iteration=\(iteration) prefixLength=\(prefixLength)"
                )
            }
            #expect(Data().withUnsafeBytes(NetworkInterfaceReader.decode)?.isEmpty == true, "seed=\(seed) iteration=\(iteration)")
        }
    }

    @Test func shortInterfaceMessageCannotBorrowBytesFromItsNeighbor() throws {
        // 缓冲区足够长，但当前消息的声明长度容不下结构体。不能读到下一条合法消息里。
        let packet = makeInterfaceMessage(index: 7, name: "en0", upload: 1, download: 2, extra: 0)
        let minimum = MemoryLayout<if_msghdr2>.stride + MemoryLayout<sockaddr_dl>.size
        for length in 4..<minimum {
            var first = Data(packet.prefix(length))
            withUnsafeBytes(of: UInt16(length)) { first.replaceSubrange(0..<2, with: $0) }
            let joined = first + packet
            try #require(joined.withUnsafeBytes(NetworkInterfaceReader.decode) == nil, "length=\(length)")
        }
    }

    @Test func reservedInterfaceIndexNeverContributesTrafficOrHidesValidNeighbors() throws {
        let valid = makeInterfaceMessage(index: 1, name: "en0", upload: 42, download: 37, extra: 0)
        for padding in 0...7 {
            let invalid = makeInterfaceMessage(index: 0, name: "en1", upload: .max, download: .max, extra: padding)
            for data in [invalid + valid, valid + invalid] {
                let decoded = try #require(data.withUnsafeBytes(NetworkInterfaceReader.decode))
                try #require(decoded.count == 1 && decoded[1]?.upload == 42 && decoded[1]?.download == 37,
                             "padding=\(padding), indices=\(decoded.keys)")
            }
        }
    }

    @Test func networkParserSurvivesArbitraryAndMutatedBytes() {
        let seed = propertySeed(0xF022)
        let count = propertyCaseCount(0xF022)
        var rng = SeededGenerator(seed: seed)

        for iteration in 0..<count {
            let length = rng.int(in: 0...512)
            var bytes = [UInt8](repeating: 0, count: length)
            for index in bytes.indices { bytes[index] = UInt8(rng.int(in: 0...255)) }
            _ = Data(bytes).withUnsafeBytes(NetworkInterfaceReader.decode)

            var valid = makeInterfaceMessage(
                index: 4,
                name: "en0",
                upload: rng.uint64Value(),
                download: rng.uint64Value(),
                extra: rng.int(in: 0...8)
            )
            for _ in 0..<rng.int(in: 1...4) {
                let position = rng.int(in: 0...(valid.count - 1))
                valid[position] = UInt8(rng.int(in: 0...255))
            }
            // 不应崩溃；结果要么拒绝（nil），要么是一组合法字典值。
            if let decoded = valid.withUnsafeBytes(NetworkInterfaceReader.decode) {
                #expect(decoded.keys.allSatisfy { $0 > 0 }, "seed=\(seed) iteration=\(iteration)")
            }
        }
    }

    // MARK: - Wi-Fi association evidence (v1.5.0)

    @Test func wifiAssociationRequiresAssociationEvidenceNotJustPowerOn() {
        let seed = propertySeed(0x11F1)
        let count = propertyCaseCount(0x11F1)
        var rng = SeededGenerator(seed: seed)
        let ssids: [String?] = [nil, "", " ", "Home Wi-Fi"]

        for iteration in 0..<count {
            let powerOn = rng.bool()
            let hasChannel = rng.bool()
            let ssid = rng.element(of: ssids)
            let info: [String: Any]? = switch rng.int(in: 0...7) {
            case 0: nil
            case 1: [:]
            case 2: ["CHANNEL": 36]
            case 3: ["SSID_STR": ""]
            case 4: ["SSID_STR": "Home Wi-Fi"]
            case 5: ["SSID": Data()]
            case 6: ["SSID": Data([1, 2, 3])]
            default: ["OTHER": "value"]
            }
            let actual = NetworkMonitor.wifiAssociationState(
                powerOn: powerOn,
                hasChannel: hasChannel,
                ssid: ssid,
                airportInfo: info
            )
            var expected = powerOn
            if expected {
                expected = hasChannel || !(ssid ?? "").isEmpty
                if !expected, let info {
                    expected = info["CHANNEL"] != nil
                        || (info["SSID_STR"] as? String).map { !$0.isEmpty } == true
                        || (info["SSID"] as? Data).map { !$0.isEmpty } == true
                }
            }
            #expect(actual == expected, "seed=\(seed) iteration=\(iteration) powerOn=\(powerOn) channel=\(hasChannel) ssid=\(String(describing: ssid)) info=\(String(describing: info))")
        }
    }

    // MARK: - Memory breakdown / unsigned underflow (v1.7.0)

    @Test func memoryUsageNeverUnderflowsAndFollowsFormula() {
        let seed = propertySeed(0x4D454D)
        let count = propertyCaseCount(0x4D454D)
        var rng = SeededGenerator(seed: seed)
        let pageSizes: [UInt64] = [4_096, 16_384, 65_536]

        for iteration in 0..<count {
            let pageSize = rng.element(of: pageSizes)
            func pages() -> UInt64 {
                rng.chance(0.25) ? rng.element(of: [0, 1, UInt64(UInt32.max)]) : UInt64(UInt32(truncatingIfNeeded: rng.next()))
            }
            let counts = MemoryPageCounts(
                wired: pages(), compressed: pages(), purgeable: pages(), fileBacked: pages(),
                free: pages(), speculative: pages(), internalPages: pages()
            )
            // 参照模型在带符号的页数上做差，最后才转字节。覆盖可用量 + 缓存恰好等于物理内存的分支。
            let app = max(0, Int64(counts.internalPages) - Int64(counts.purgeable))
            let free = max(0, Int64(counts.free) - Int64(counts.speculative))
            let cached = Int64(counts.fileBacked + counts.purgeable)
            let threshold = (free + cached) * Int64(pageSize)
            let physical = rng.element(of: [
                max(0, threshold - 1), threshold, threshold + 1, Int64(pages() * pageSize)
            ])
            let usage = MemoryMonitor.usage(from: counts, pageSize: pageSize, physicalMemory: UInt64(physical))
            let internalBytes = counts.internalPages * pageSize
            let expectedApp = UInt64(app) * pageSize
            let expectedCached = UInt64(cached) * pageSize
            let expectedAvailable = UInt64(free) * pageSize
            let remaining = physical - threshold
            let breakdown = UInt64(app) + counts.wired + counts.compressed
            let expectedUsed = remaining > 0 ? UInt64(remaining) : breakdown * pageSize

            #expect(usage.appBytes == expectedApp, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.appBytes <= internalBytes, "seed=\(seed) iteration=\(iteration) underflow")
            #expect(usage.cachedBytes == expectedCached, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.availableBytes == expectedAvailable, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.usedBytes == expectedUsed, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.wiredBytes == counts.wired * pageSize, "seed=\(seed) iteration=\(iteration)")
            #expect(usage.compressedBytes == counts.compressed * pageSize, "seed=\(seed) iteration=\(iteration)")
        }
    }

    @Test func memoryAppMemoryIsZeroWhenPurgeableExceedsInternalPages() {
        // 直观覆盖历史上溢出的边界：internalBytes < purgeable 时旧实现会回绕成 UInt64.max 附近。
        let pageSize: UInt64 = 16_384
        for internalPages in UInt64(0)...8 {
            for purgeablePages in UInt64(0)...8 {
                let counts = MemoryPageCounts(
                    wired: 1,
                    compressed: 1,
                    purgeable: purgeablePages,
                    fileBacked: 2,
                    free: 3,
                    speculative: 4,
                    internalPages: internalPages
                )
                let usage = MemoryMonitor.usage(
                    from: counts,
                    pageSize: pageSize,
                    physicalMemory: 1_000_000
                )
                let expected = internalPages > purgeablePages
                    ? (internalPages - purgeablePages) * pageSize
                    : 0
                #expect(usage.appBytes == expected, "internalPages=\(internalPages) purgeablePages=\(purgeablePages)")
            }
        }
    }
}

// MARK: - Generators / oracles

private struct CPUTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32
}

private func randomCPUTicks(_ rng: inout SeededGenerator) -> CPUTicks {
    CPUTicks(
        user: UInt32(truncatingIfNeeded: rng.next()),
        system: UInt32(truncatingIfNeeded: rng.next()),
        idle: UInt32(truncatingIfNeeded: rng.next()),
        nice: UInt32(truncatingIfNeeded: rng.next())
    )
}

private func randomInterfaces(_ rng: inout SeededGenerator) -> NetworkInterfaceCounters {
    var result: NetworkInterfaceCounters = [:]
    for index in UInt32(0)...6 where rng.chance(0.55) {
        result[index] = (upload: rng.uint64Value(), download: rng.uint64Value())
    }
    return result
}

/// 与 `NetworkRateSampler` 独立维护状态的参考模型：失败读重建基线，逐接口丢弃回退差值。
private struct NetworkRateOracle {
    private var previous: (interfaces: NetworkInterfaceCounters, timestamp: TimeInterval)?

    mutating func sample(
        interfaces: NetworkInterfaceCounters?,
        timestamp: TimeInterval
    ) -> (upload: Double, download: Double) {
        guard let interfaces else {
            previous = nil
            return (0, 0)
        }
        let old = previous
        previous = (interfaces, timestamp)
        guard let old, timestamp > old.timestamp else { return (0, 0) }

        var upload = 0.0
        var download = 0.0
        for (index, current) in interfaces {
            guard let previous = old.interfaces[index] else { continue }
            if current.upload >= previous.upload { upload += Double(current.upload - previous.upload) }
            if current.download >= previous.download { download += Double(current.download - previous.download) }
        }
        let elapsed = timestamp - old.timestamp
        return (upload / elapsed, download / elapsed)
    }
}

private func makeInterfaceMessage(
    index: UInt16,
    name: String,
    upload: UInt64,
    download: UInt64,
    extra: Int
) -> Data {
    var header = if_msghdr2()
    header.ifm_msglen = UInt16(
        MemoryLayout<if_msghdr2>.stride
            + MemoryLayout<sockaddr_dl>.stride
            + extra
    )
    header.ifm_type = UInt8(RTM_IFINFO2)
    header.ifm_index = index
    header.ifm_data.ifi_obytes = upload
    header.ifm_data.ifi_ibytes = download

    var address = sockaddr_dl()
    address.sdl_family = UInt8(AF_LINK)
    address.sdl_nlen = UInt8(name.utf8.count)
    withUnsafeMutableBytes(of: &address.sdl_data) { raw in
        for (offset, byte) in name.utf8.enumerated() {
            raw[offset] = byte
        }
    }

    var data = withUnsafeBytes(of: &header) { Data($0) }
    withUnsafeBytes(of: &address) { data.append(contentsOf: $0) }
    data.append(Data(count: extra))
    return data
}

private func randomAddressMessage(_ rng: inout SeededGenerator) -> Data {
    var address = ifa_msghdr()
    let payloadLength = rng.int(in: 0...8)
    address.ifam_msglen = UInt16(MemoryLayout<ifa_msghdr>.stride + payloadLength)
    address.ifam_type = UInt8(RTM_NEWADDR)
    var data = withUnsafeBytes(of: &address) { Data($0) }
    data.append(Data((0..<payloadLength).map { _ in UInt8(rng.int(in: 0...255)) }))
    return data
}
