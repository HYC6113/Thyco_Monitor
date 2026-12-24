import Foundation
import Testing
@testable import Thyco_Monitor

/// 历史 bug 的属性回归：测速统计、历史选服、目录筛选、身份合并与 colo 兼容。
@Suite(.serialized)
struct SpeedTestPropertyTests {
    // MARK: - Statistics (v1.8.0+)

    @Test func percentileMatchesSortedRankAndMetamorphicLaws() {
        let seed = propertySeed(0x50E0)
        let count = propertyCaseCount(0x50E0)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            let valueCount = rng.int(in: 0...25)
            var values: [Double] = []
            values.reserveCapacity(valueCount)
            for _ in 0..<valueCount {
                if rng.chance(0.05) {
                    values.append(rng.bool() ? .nan : (rng.bool() ? .infinity : -.infinity))
                } else {
                    values.append(rng.double(in: -100_000...100_000))
                }
            }
            let fraction = rng.double(in: 0...1)
            let clean = values.filter(\.isFinite).sorted()
            let result = SpeedTestMath.percentile(values, fraction)

            guard !clean.isEmpty else {
                #expect(result == nil, "seed=\(seed) iteration=\(iteration)")
                continue
            }
            guard let result else {
                Issue.record("nil percentile for non-empty finite input, seed=\(seed) iteration=\(iteration)")
                continue
            }
            let rank = fraction * Double(clean.count - 1)
            let lower = Int(rank)
            let upper = min(lower + 1, clean.count - 1)
            let expected = clean[lower] + (clean[upper] - clean[lower]) * (rank - Double(lower))

            #expect(result.isFinite, "seed=\(seed) iteration=\(iteration)")
            #expect(result >= clean[0] - 1e-9 && result <= clean[clean.count - 1] + 1e-9, "seed=\(seed) iteration=\(iteration)")
            #expect(abs(result - expected) <= 1e-9, "seed=\(seed) iteration=\(iteration) got=\(result) expected=\(expected)")
            #expect(
                SpeedTestMath.percentile(values.shuffled(using: &rng), fraction) == result,
                "seed=\(seed) iteration=\(iteration)"
            )
        }
    }

    @Test func pingAndJitterSatisfyStatisticalProperties() {
        let seed = propertySeed(0x51D9)
        let count = propertyCaseCount(0x51D9)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            let sampleCount = rng.int(in: 1...20)
            let samples = (0..<sampleCount).map { _ in rng.double(in: 0.01...500) }
            guard let stats = SpeedTestMath.pingAndJitter(samples: samples) else {
                Issue.record("nil stats for positive samples, seed=\(seed) iteration=\(iteration)")
                continue
            }
            let sorted = samples.sorted()
            #expect(stats.ping >= sorted[0] - 1e-9 && stats.ping <= sorted[sorted.count - 1] + 1e-9, "seed=\(seed) iteration=\(iteration)")
            #expect(stats.jitter >= 0 && stats.jitter.isFinite, "seed=\(seed) iteration=\(iteration)")

            var expectedJitter = 0.0
            for index in 1..<samples.count {
                expectedJitter += abs(samples[index] - samples[index - 1])
            }
            if samples.count == 1 {
                #expect(stats.jitter == 0, "seed=\(seed) iteration=\(iteration)")
            } else {
                expectedJitter /= Double(samples.count - 1)
                #expect(abs(stats.jitter - expectedJitter) <= 1e-9, "seed=\(seed) iteration=\(iteration)")
            }

            // 平移与正比例变换的等变性（jitter 对相邻差是 1 次齐次的）。
            let shift = 1_234.5
            let scale = 2.5
            let shifted = samples.map { $0 + shift }
            let scaled = samples.map { $0 * scale }
            let shiftedStats = SpeedTestMath.pingAndJitter(samples: shifted)
            let scaledStats = SpeedTestMath.pingAndJitter(samples: scaled)
            #expect(shiftedStats != nil && scaledStats != nil, "seed=\(seed) iteration=\(iteration)")
            if let shiftedStats, let scaledStats {
                #expect(abs(shiftedStats.ping - (stats.ping + shift)) <= 1e-8, "seed=\(seed) iteration=\(iteration)")
                #expect(abs(shiftedStats.jitter - stats.jitter) <= 1e-8, "seed=\(seed) iteration=\(iteration)")
                #expect(abs(scaledStats.ping - stats.ping * scale) <= 1e-8, "seed=\(seed) iteration=\(iteration)")
                #expect(abs(scaledStats.jitter - stats.jitter * scale) <= 1e-8, "seed=\(seed) iteration=\(iteration)")
            }
            #expect(
                SpeedTestMath.pingAndJitter(samples: Array(samples.reversed()))?.ping == stats.ping,
                "seed=\(seed) iteration=\(iteration)"
            )
        }
    }

    @Test func throughputWindowMatchesSlidingWindowOracle() {
        let seed = propertySeed(0x57A1E)
        let count = propertyCaseCount(0x57A1E)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            var window = SpeedTestThroughputWindow()
            var oracle = ThroughputWindowOracle()
            var elapsed = 0.0
            var bytes: Int64 = 0
            for step in 0..<30 {
                elapsed += rng.double(in: 0.01...0.25)
                bytes += Int64(rng.int(in: 0...500_000))
                let actual = window.append(bytes: bytes, elapsed: elapsed)
                let expected = oracle.append(bytes: bytes, elapsed: elapsed)
                if let expected {
                    guard let actual else {
                        Issue.record("nil window output, seed=\(seed) iteration=\(iteration) step=\(step)")
                        continue
                    }
                    #expect(actual.isFinite && actual >= 0, "seed=\(seed) iteration=\(iteration) step=\(step)")
                    #expect(abs(actual - expected) <= max(1e-9, expected * 1e-12), "seed=\(seed) iteration=\(iteration) step=\(step)")
                } else {
                    #expect(actual == nil, "seed=\(seed) iteration=\(iteration) step=\(step)")
                }
            }
        }
    }

    @Test func gaugeFractionIsMonotonicAndCalibrated() {
        let marks = SpeedTestMath.gaugeMarks
        let lastIndex = Double(marks.count - 1)
        for (index, mark) in marks.enumerated() {
            let fraction = SpeedTestMath.gaugeFraction(megabits: mark * 8)
            #expect(abs(fraction - Double(index) / lastIndex) < 1e-12, "mark=\(mark)")
        }
        #expect(SpeedTestMath.gaugeFraction(megabits: -1) == 0)
        #expect(SpeedTestMath.gaugeFraction(megabits: 0) == 0)
        #expect(SpeedTestMath.gaugeFraction(megabits: 800) == 1)
        #expect(SpeedTestMath.gaugeFraction(megabits: 8_000) == 1)
        #expect(SpeedTestMath.gaugeFraction(megabits: .nan) == 0)
        #expect(SpeedTestMath.gaugeFraction(megabits: .infinity) == 0)

        let seed = propertySeed(0x6A06E)
        var rng = SeededGenerator(seed: seed)
        let values = (0..<500).map { _ in rng.double(in: -10...2_000) }
        let fractions = values.map(SpeedTestMath.gaugeFraction).enumerated().map { (values[$0.offset], $0.element) }
            .sorted { $0.0 < $1.0 }
        for (lhs, rhs) in zip(fractions, fractions.dropFirst()) {
            #expect(rhs.1 >= lhs.1, "seed=\(seed) lhs=\(lhs) rhs=\(rhs)")
        }
        #expect(fractions.allSatisfy { $0.1.isFinite && (0...1).contains($0.1) }, "seed=\(seed)")
    }

    @Test func adaptiveUploadSizeIsAlwaysBoundedAndMatchesFormula() {
        let seed = propertySeed(0xA11)
        let count = propertyCaseCount(0xA11)
        var rng = SeededGenerator(seed: seed)
        let lower = 16 * 1_024
        let upper = 4 * 1_024 * 1_024
        for iteration in 0..<count {
            let current = rng.int(in: lower...upper)
            let elapsed = rng.double(in: -1...20)
            let result = SpeedTestMath.nextUploadSize(current: current, elapsed: elapsed)
            let ratio = min(2, max(0.5, 0.5 / max(elapsed, 0.001)))
            let expected = min(upper, max(lower, Int(Double(current) * ratio)))
            #expect(result == expected, "seed=\(seed) iteration=\(iteration) current=\(current) elapsed=\(elapsed)")
            #expect((lower...upper).contains(result), "seed=\(seed) iteration=\(iteration) result=\(result)")
        }
    }

    // MARK: - History / selection (v1.8.1)

    @Test func historyFinalistsFollowEligibilityAndUnionInvariants() {
        let seed = propertySeed(0xF1A)
        let count = propertyCaseCount(0xF1A)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<count {
            let serverCount = rng.int(in: 0...10)
            let ranked = (0..<serverCount).map(makeServer)
            let bestScore = rng.double(in: 100...1_000)
            var scores: [String: Double] = [:]
            for server in ranked where rng.chance(0.6) {
                scores[server.name] = rng.chance(0.35)
                    ? rng.double(in: 0.01...(bestScore * 0.45))
                    : rng.double(in: (bestScore * 0.55)...(bestScore * 1.2))
            }
            if let first = ranked.first, scores[first.name] == nil, rng.chance(0.7) {
                scores[first.name] = bestScore
            }

            let result = SpeedTestServerHistory.finalists(ranked: ranked, megabits: scores, key: \.name)
            let actualBest = ranked.compactMap { scores[$0.name] }.max() ?? 0
            let eligible = ranked.filter { server in
                guard let score = scores[server.name] else { return true }
                return score >= actualBest * 0.5
            }
            var seen = Set<URL>()
            let latencyTop = Array(eligible.prefix(3))
            let proven = eligible
                .compactMap { server in scores[server.name].map { (server: server, score: $0) } }
                .sorted { $0.score > $1.score }
                .prefix(2)
                .map(\.server)
            let expected = (latencyTop + proven).filter { seen.insert($0.downloadURL).inserted }

            #expect(result.count == Set(result.map(\.downloadURL)).count, "seed=\(seed) iteration=\(iteration) duplicates")
            #expect(Set(result.map(\.downloadURL)) == Set(expected.map(\.downloadURL)), "seed=\(seed) iteration=\(iteration)")
            #expect(
                result.prefix(latencyTop.count).map(\.downloadURL) == latencyTop.map(\.downloadURL),
                "seed=\(seed) iteration=\(iteration)"
            )
            #expect(result.allSatisfy { server in
                guard let score = scores[server.name] else { return true }
                return score >= actualBest * 0.5
            }, "seed=\(seed) iteration=\(iteration)")
        }
    }

    @Test func historyKeyIsNormalizedAndExitIsolationHolds() {
        let seed = propertySeed(0x4B59)
        let count = propertyCaseCount(0x4B59)
        var rng = SeededGenerator(seed: seed)
        let ips = ["203.0.113.1", "203.0.113.2", "2001:DB8::1"]
        for iteration in 0..<count {
            let server = makeServer(rng.int(in: 0...50))
            let ip = rng.element(of: ips)
            let padded = "  \(ip.uppercased()) \n"
            let direct = SpeedTestServerHistory.key(for: server, publicIP: ip, usesProxyRoute: false)
            let proxy = SpeedTestServerHistory.key(for: server, publicIP: ip, usesProxyRoute: true)
            let trimmed = SpeedTestServerHistory.key(for: server, publicIP: padded, usesProxyRoute: false)
            #expect(direct != nil && proxy != nil, "seed=\(seed) iteration=\(iteration)")
            #expect(direct == trimmed, "seed=\(seed) iteration=\(iteration)")
            #expect(direct != proxy, "seed=\(seed) iteration=\(iteration)")

            let otherIP = rng.element(of: ips.filter { $0 != ip })
            let otherIPKey = SpeedTestServerHistory.key(for: server, publicIP: otherIP, usesProxyRoute: false)
            #expect(direct != otherIPKey, "seed=\(seed) iteration=\(iteration) ip mixing")
            #expect(SpeedTestServerHistory.key(for: server, publicIP: nil, usesProxyRoute: false) == nil)
            #expect(SpeedTestServerHistory.key(for: server, publicIP: " \n\t ", usesProxyRoute: true) == nil)
        }
    }

    @Test func ooklaCandidateSelectionFollowsRouteAndHongKongPolicy() {
        #expect(OoklaServerDirectory.proxyProbeCount == 8)
        let seed = propertySeed(0x00C1A)
        let count = propertyCaseCount(0x00C1A)
        var rng = SeededGenerator(seed: seed)
        let countries = ["HK", "hk", "Hk", "US", "CN", "JP", "NL"]

        for iteration in 0..<count {
            let nearestCount = rng.int(in: 0...30)
            let hongKongCount = rng.int(in: 0...30)
            let nearest = (0..<nearestCount).map { index in
                randomRecord(&rng, prefix: "n\(index)", country: rng.element(of: countries))
            }
            let hongKong = (0..<hongKongCount).map { index in
                randomRecord(&rng, prefix: "h\(index)", country: rng.element(of: countries))
            }

            let proxy = OoklaServerDirectory.candidates(
                nearest: nearest,
                hongKong: hongKong,
                usesSystemProxy: true
            )
            let nearestHTTPS = nearest.filter { $0.httpsFunctional && !$0.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            #expect(proxy == Array(nearestHTTPS.prefix(OoklaServerDirectory.proxyProbeCount)), "seed=\(seed) iteration=\(iteration) proxy")

            let direct = OoklaServerDirectory.candidates(
                nearest: nearest,
                hongKong: hongKong,
                usesSystemProxy: false
            )
            let nearestHK = nearestHTTPS.filter { $0.countryCode.caseInsensitiveCompare("HK") == .orderedSame }
            let hongKongHTTPS = hongKong.filter { $0.httpsFunctional && !$0.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let expectedDirect: [OoklaServerRecord] = if !nearestHK.isEmpty {
                Array(nearestHK.prefix(20))
            } else {
                Array(hongKongHTTPS.filter { $0.countryCode.caseInsensitiveCompare("HK") == .orderedSame }.prefix(20))
            }
            #expect(direct == expectedDirect, "seed=\(seed) iteration=\(iteration) direct")
            #expect(direct.allSatisfy { $0.httpsFunctional && $0.countryCode.caseInsensitiveCompare("HK") == .orderedSame }, "seed=\(seed) iteration=\(iteration)")
            #expect(direct.allSatisfy { !$0.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "seed=\(seed) iteration=\(iteration)")
        }
    }

    // MARK: - Identity merging / Cloudflare shape compatibility (v1.8.2)

    @Test func identityMergingOnlyFillsGapsForTheSameAddress() {
        let seed = propertySeed(0x1DE7)
        let count = propertyCaseCount(0x1DE7)
        var rng = SeededGenerator(seed: seed)
        let ips = ["203.0.113.1", "203.0.113.2", "2001:DB8::1", ""]

        for iteration in 0..<count {
            let selfIP = rng.element(of: ips)
            let otherIP = rng.chance(0.5) ? selfIP : rng.element(of: ips)
            let a = randomPublicInfo(&rng, ip: selfIP)
            let b = randomPublicInfo(&rng, ip: otherIP)
            let merged = a.fillingGaps(from: b)

            if a.ip.isEmpty {
                #expect(merged == b, "seed=\(seed) iteration=\(iteration) empty ip")
            } else if b.ip.lowercased() != a.ip.lowercased() {
                #expect(merged == a, "seed=\(seed) iteration=\(iteration) different ip")
            } else {
                var expected = a
                if expected.countryCode == nil { expected.countryCode = b.countryCode }
                if expected.countryName == nil { expected.countryName = b.countryName }
                if expected.region == nil { expected.region = b.region }
                if expected.city == nil { expected.city = b.city }
                if expected.latitude == nil { expected.latitude = b.latitude }
                if expected.longitude == nil { expected.longitude = b.longitude }
                if expected.timeZoneID == nil { expected.timeZoneID = b.timeZoneID }
                if expected.isp == nil { expected.isp = b.isp }
                if expected.asn == nil { expected.asn = b.asn }
                if expected.colo == nil { expected.colo = b.colo }
                if expected.chinese == nil { expected.chinese = b.chinese }
                #expect(merged == expected, "seed=\(seed) iteration=\(iteration) same ip")
                #expect(merged.fillingGaps(from: b) == merged, "seed=\(seed) iteration=\(iteration) idempotence")
            }
        }
    }

    @Test func cloudflareMetaAcceptsStringAndObjectColoShapes() throws {
        let seed = propertySeed(0xC010)
        let count = propertyCaseCount(0xC010)
        var rng = SeededGenerator(seed: seed)
        let codes = ["HKG", "LAX", "NRT", "SJC", ""]

        for iteration in 0..<count {
            let expected = rng.element(of: codes)
            let style = rng.int(in: 0...3)
            var payload: [String: Any] = [
                "clientIp": "203.0.113.\(rng.int(in: 1...254))",
                "country": "HK",
                "city": "Hong Kong"
            ]
            switch style {
            case 0:
                payload["colo"] = expected
            case 1:
                payload["colo"] = ["iata": expected, "lat": 22.3]
            case 2:
                payload["colo"] = NSNull()
            default:
                payload["colo"] = ["iata": NSNull()]
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            let info = PublicNetworkInfo.cloudflareMeta(data)
            let expectedColo: String? = (style == 2 || style == 3 || expected.isEmpty) ? nil : expected
            #expect(info?.colo == expectedColo, "seed=\(seed) iteration=\(iteration) style=\(style)")
            #expect(info?.ip == payload["clientIp"] as? String, "seed=\(seed) iteration=\(iteration)")
        }
    }
}

// MARK: - Generators / oracles

private func makeServer(_ index: Int) -> SpeedTestServer {
    let url = URL(string: "https://s\(index).example/speedtest/random4000x4000.jpg")!
    return SpeedTestServer(
        name: "s\(index)",
        sponsor: "Sponsor \(index)",
        countryCode: "HK",
        latencyURL: URL(string: "https://s\(index).example/speedtest/latency.txt")!,
        downloadURL: url,
        uploadURL: URL(string: "https://s\(index).example/speedtest/upload.php")!
    )
}

private func randomRecord(
    _ rng: inout SeededGenerator,
    prefix: String,
    country: String
) -> OoklaServerRecord {
    let host: String = rng.chance(0.1)
        ? rng.element(of: ["", "   "])
        : "\(prefix)-\(rng.int(in: 0...9_999)).example:8080"
    return OoklaServerRecord(
        name: "City \(rng.int(in: 0...100))",
        sponsor: "ISP",
        countryCode: country,
        host: host,
        httpsFunctional: rng.chance(0.8)
    )
}

private func randomPublicInfo(_ rng: inout SeededGenerator, ip: String) -> PublicNetworkInfo {
    var info = PublicNetworkInfo(ip: ip)
    let cities = ["Hong Kong", "Shanghai", "Tokyo"]
    let zones = ["Asia/Hong_Kong", "Asia/Shanghai", "Asia/Tokyo"]
    if rng.chance(0.7) { info.countryCode = rng.element(of: ["HK", "CN", "JP", "US"]) }
    if rng.chance(0.5) { info.countryName = rng.element(of: ["Hong Kong", "China", "Japan"]) }
    if rng.chance(0.5) { info.region = "Region" }
    if rng.chance(0.7) { info.city = rng.element(of: cities) }
    if rng.chance(0.3) { info.latitude = rng.double(in: -90...90) }
    if rng.chance(0.3) { info.longitude = rng.double(in: -180...180) }
    if rng.chance(0.7) { info.timeZoneID = rng.element(of: zones) }
    if rng.chance(0.6) { info.isp = "ISP \(rng.int(in: 0...20))" }
    if rng.chance(0.5) { info.asn = "AS\(rng.int(in: 1...65535))" }
    if rng.chance(0.5) { info.colo = rng.element(of: ["HKG", "LAX", "NRT"]) }
    if rng.chance(0.2) {
        info.chinese = ChineseIPLocation(
            province: rng.chance(0.5) ? "廣東省" : nil,
            city: rng.chance(0.5) ? "深圳市" : nil,
            isp: rng.chance(0.5) ? "中国电信" : nil
        )
    }
    return info
}

/// 与 `SpeedTestThroughputWindow` 独立的滑动窗口参考实现。
private struct ThroughputWindowOracle {
    private static let span = 0.9
    private var samples: [(bytes: Int64, elapsed: Double)] = [(0, 0)]

    mutating func append(bytes: Int64, elapsed: Double) -> Double? {
        samples.append((bytes, elapsed))
        samples.removeAll { elapsed - $0.elapsed > Self.span }
        guard let first = samples.first, elapsed - first.elapsed >= 0.25 else { return nil }
        let seconds = elapsed - first.elapsed
        guard bytes > first.bytes, seconds > 0.05 else { return 0 }
        return Double(bytes - first.bytes) * 8 / seconds / 1_000_000
    }
}
