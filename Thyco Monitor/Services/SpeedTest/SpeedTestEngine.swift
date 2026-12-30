import Foundation

nonisolated enum SpeedTestError: Error, Equatable {
    case noData
    case noServer
    case httpStatus(Int)
    case insufficientLatencySamples
}

nonisolated struct LatencyMeasurement: Sendable {
    let pingMilliseconds: Double
    let jitterMilliseconds: Double
}

/// 历史键随本轮选服结果传递，记录成绩时不再重新读取可能已经改变的代理设置。
nonisolated struct SpeedTestSelection: Sendable {
    let server: SpeedTestServer
    let historyKey: String?
}

/// 预取的候选节点目录。目录请求冷启动最慢，面板打开时先取；延迟仍在开测时现测。
nonisolated struct SpeedTestCandidates: Sendable {
    /// 代理客户端切换出口不会改动系统代理设置，过久的目录可能对应旧出口。
    private static let lifetime: Duration = .seconds(120)

    let servers: [SpeedTestServer]
    let usesProxyRoute: Bool
    let fetchedAt: ContinuousClock.Instant

    func isUsable(forProxyRoute usesProxyRoute: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        !servers.isEmpty && self.usesProxyRoute == usesProxyRoute && fetchedAt.duration(to: now) < Self.lifetime
    }
}

/// 测量边界集中配置。生产路径留空端点，开测时向 Ookla 目录选择节点；测试可直接注入 URL。
nonisolated struct SpeedTestConfiguration: Sendable {
    var latencyURL: URL?
    var downloadURL: URL?
    var uploadURL: URL?
    var transferDuration: Duration = .seconds(10)
    var warmupDuration: Duration = .seconds(1)
}

/// 到指定 HTTP 端点的吞吐量与空闲延迟。无共享可变状态，每次传输拥有独立会话。
nonisolated struct SpeedTestEngine: Sendable {
    private let configuration: SpeedTestConfiguration
    private let makeSessionConfiguration: @Sendable () -> URLSessionConfiguration
    private let history: SpeedTestServerHistory
    private static let uploadPayload = Data(count: 4 * 1024 * 1024)

    init(
        configuration: SpeedTestConfiguration = SpeedTestConfiguration(),
        // 默认使用系统网络设置，以便测速能反映 macOS 当前启用的 HTTP/SOCKS 代理或直连路径。
        makeSessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { SpeedTestEngine.sessionConfiguration() },
        history: SpeedTestServerHistory = SpeedTestServerHistory()
    ) {
        precondition(configuration.transferDuration > configuration.warmupDuration)
        precondition(configuration.warmupDuration >= .zero)
        self.configuration = configuration
        self.makeSessionConfiguration = makeSessionConfiguration
        self.history = history
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
        ]
        return configuration
    }

    /// 显式绕过系统 HTTP/SOCKS 代理，让目录和测速都从本机直连出口出去。
    /// 生产默认不使用此配置；它保留给需要强制直连的调用方和诊断场景。
    static func directSessionConfiguration() -> URLSessionConfiguration {
        let configuration = sessionConfiguration()
        configuration.connectionProxyDictionary = [:]
        return configuration
    }

    @concurrent
    func fetchCandidates() async throws -> SpeedTestCandidates {
        try Task.checkCancellation()
        let sessionConfiguration = makeSessionConfiguration()
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let usesProxyRoute = OoklaServerDirectory.usesProxyRoute(for: sessionConfiguration)
        return SpeedTestCandidates(
            servers: try await OoklaServerDirectory.candidateServers(session: session, usesProxyRoute: usesProxyRoute),
            usesProxyRoute: usesProxyRoute,
            fetchedAt: .now
        )
    }

    /// 固定端点直接返回；否则按延迟和历史成绩选出几台 Ookla 节点，再由试下载决定。
    /// `prefetched` 仍对应当前网络路径时省去目录请求。
    @concurrent
    func resolveServer(
        prefetched: SpeedTestCandidates? = nil,
        publicIP: @Sendable () async -> String? = { nil }
    ) async throws -> SpeedTestSelection {
        try Task.checkCancellation()
        if let downloadURL = configuration.downloadURL, let uploadURL = configuration.uploadURL {
            let server = SpeedTestServer(
                name: "",
                sponsor: "",
                countryCode: "",
                latencyURL: configuration.latencyURL ?? downloadURL,
                downloadURL: downloadURL,
                uploadURL: uploadURL
            )
            return SpeedTestSelection(server: server, historyKey: nil)
        }
        let sessionConfiguration = makeSessionConfiguration()
        // 延迟探测与试测共用会话：试测在探测刚建立的连接上进行，不再承担冷启动握手。
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let usesProxyRoute = OoklaServerDirectory.usesProxyRoute(for: sessionConfiguration)
        let candidates = if let prefetched, prefetched.isUsable(forProxyRoute: usesProxyRoute) {
            prefetched.servers
        } else {
            try await OoklaServerDirectory.candidateServers(session: session, usesProxyRoute: usesProxyRoute)
        }
        let ranked = try await OoklaServerDirectory.rankedByLatency(
            candidates,
            session: session,
            coldStartTimeout: usesProxyRoute ? 6 : 2,
            sampleTimeout: usesProxyRoute ? 4 : 2
        )
        // 身份刷新与目录探测并行；还没有本轮出口信息时跳过历史，不能沿用界面保留的旧 IP。
        let ip = await publicIP()
        try Task.checkCancellation()
        let finalists = SpeedTestServerHistory.finalists(ranked: ranked, megabits: history.megabits()) {
            SpeedTestServerHistory.key(for: $0, publicIP: ip, usesProxyRoute: usesProxyRoute)
        }
        let server = try await fastestByTrial(finalists, session: session)
        return SpeedTestSelection(
            server: server,
            historyKey: SpeedTestServerHistory.key(for: server, publicIP: ip, usesProxyRoute: usesProxyRoute)
        )
    }

    /// 记下正式测速的下载成绩，供之后选服参考。固定端点不记录。
    func recordDownload(_ megabits: Double, for selection: SpeedTestSelection) {
        guard let key = selection.historyKey else { return }
        history.record(megabits, for: key)
    }

    func clearServerHistory() {
        history.clear()
    }

    private static let trialFirstByteTimeout: Duration = .seconds(1)
    private static let trialRampDuration: Duration = .milliseconds(400)
    private static let trialWindowDuration: Duration = .seconds(1)

    /// 各候选依次独占试下载窗口，避免争用本机带宽或错开的结束时间影响比较。
    /// 试测都没有数据时退回第一台。`finalists` 延迟低的在前且非空。
    func fastestByTrial(_ finalists: [SpeedTestServer], session: URLSession) async throws -> SpeedTestServer {
        try Task.checkCancellation()
        guard var best = finalists.first else { throw SpeedTestError.noServer }
        guard finalists.count > 1 else { return best }
        var mostBytes: Int64 = 0
        for server in finalists {
            try Task.checkCancellation()
            let bytes = await trialBytes(from: server.downloadURL, session: session)
            try Task.checkCancellation()
            // 字节相同取排在前面的一台；全部无数据时保留第一台。
            if bytes > mostBytes {
                best = server
                mostBytes = bytes
            }
        }
        return best
    }

    /// 首字节到达时握手已完成，再跳过 TCP 慢启动，只计其后固定窗口内的字节。
    /// 否则短试测比的是起步快慢，起步快但持续吞吐差的节点会胜出。
    /// 首字节时限按已建立的连接设定：走代理时冷启动握手常超过 1 秒。
    private func trialBytes(from url: URL, session: URLSession) async -> Int64 {
        let clock = ContinuousClock()
        let firstByteDeadline = clock.now.advanced(by: Self.trialFirstByteTimeout)
        // 首字节检测按 50 ms 轮询，计数截止需留出余量，窗口才不会被截短。
        let limit = firstByteDeadline.advanced(by: Self.trialRampDuration + Self.trialWindowDuration + .milliseconds(200))
        let transfer = SpeedTestTransfer(direction: .download, measurementStart: clock.now, deadline: limit)
        // 下载文件可能在窗口内传完，连续请求直到 stop() 让后续请求失败。
        async let downloads: Void = {
            while true {
                let task = session.dataTask(with: Self.cacheBusted(url))
                task.delegate = transfer
                guard (try? await transfer.run(task)) != nil else { return }
            }
        }()
        let received = await Self.steadyBytes(of: transfer, clock: clock, firstByteDeadline: firstByteDeadline)
        transfer.stop()
        await downloads
        return received
    }

    private static func steadyBytes(
        of transfer: SpeedTestTransfer,
        clock: ContinuousClock,
        firstByteDeadline: ContinuousClock.Instant
    ) async -> Int64 {
        while transfer.snapshot().totalBytes == 0 {
            guard clock.now < firstByteDeadline,
                  (try? await clock.sleep(for: .milliseconds(50))) != nil else { return 0 }
        }
        let windowStart = clock.now.advanced(by: trialRampDuration)
        guard (try? await clock.sleep(until: windowStart)) != nil else { return 0 }
        let before = transfer.snapshot().totalBytes
        guard (try? await clock.sleep(until: windowStart.advanced(by: trialWindowDuration))) != nil else { return 0 }
        return transfer.snapshot().totalBytes - before
    }

    @concurrent
    func measureLatency(
        url: URL,
        onSample: @escaping @Sendable @MainActor (Double) -> Void
    ) async throws -> LatencyMeasurement {
        try Task.checkCancellation()
        let session = URLSession(configuration: makeSessionConfiguration())
        defer { session.invalidateAndCancel() }
        let clock = ContinuousClock()
        var samples: [Double] = []
        var consecutiveFailures = 0
        let total = 6

        // 首次请求预热连接；之后记录完整 HTTP 往返耗时，不将其宣称为 ICMP Ping。
        for index in 0...total {
            try Task.checkCancellation()
            var request = URLRequest(url: Self.cacheBusted(url))
            request.timeoutInterval = 4
            let start = clock.now
            do {
                let (_, response) = try await session.data(for: request)
                let elapsed = SpeedTestMath.seconds(start.duration(to: clock.now)) * 1_000
                try Self.validate(response)
                consecutiveFailures = 0
                guard index > 0 else { continue }
                samples.append(elapsed)
                await onSample(elapsed)
            } catch {
                try Task.checkCancellation()
                // HTTP 拒绝不可当作丢失一个样本继续；保留 URLError 供界面区分断网和超时。
                if error is SpeedTestError { throw error }
                consecutiveFailures += 1
                if consecutiveFailures >= 2 { throw error }
            }
        }

        guard samples.count >= 3, let stats = SpeedTestMath.pingAndJitter(samples: samples) else {
            throw SpeedTestError.insufficientLatencySamples
        }
        return LatencyMeasurement(
            pingMilliseconds: stats.ping,
            jitterMilliseconds: stats.jitter
        )
    }

    func measureDownload(
        from url: URL? = nil,
        onLive: @escaping @Sendable @MainActor (Double) -> Void
    ) async throws -> Double {
        guard let url = url ?? configuration.downloadURL else { throw SpeedTestError.noServer }
        return try await performTransfer(direction: .download, url: url, onLive: onLive)
    }

    func measureUpload(
        to url: URL? = nil,
        onLive: @escaping @Sendable @MainActor (Double) -> Void
    ) async throws -> Double {
        guard let url = url ?? configuration.uploadURL else { throw SpeedTestError.noServer }
        return try await performTransfer(direction: .upload, url: url, onLive: onLive)
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else { throw SpeedTestError.httpStatus(http.statusCode) }
    }

    /// 每条并发连接单独计数，连续失败只重试一次。成功后恢复额度。
    nonisolated struct TransferRetry {
        private var used = false

        mutating func succeeded() { used = false }

        mutating func consume(for error: Error, at now: ContinuousClock.Instant, before deadline: ContinuousClock.Instant) -> Bool {
            guard !used, now < deadline, let error = error as? URLError else { return false }
            switch error.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable:
                used = true
                return true
            default:
                return false
            }
        }
    }

    /// 正式传输以 deadline 为唯一截止；公共配置的 8s 请求超时短于 10s 测量窗，
    /// 单路流停顿会被误判成本轮失败（系统代理下握手更慢，更容易触发）。
    static func transferSessionConfiguration(
        from base: URLSessionConfiguration,
        transferDuration: Duration
    ) -> URLSessionConfiguration {
        let seconds = SpeedTestMath.seconds(transferDuration)
        base.timeoutIntervalForRequest = max(base.timeoutIntervalForRequest, seconds + 3)
        base.timeoutIntervalForResource = max(base.timeoutIntervalForResource, seconds + 5)
        return base
    }

    private static func cacheBusted(_ url: URL) -> URL {
        url.appending(queryItems: [URLQueryItem(name: "r", value: UUID().uuidString)])
    }

    @concurrent
    private func performTransfer(
        direction: SpeedTestTransfer.Direction,
        url: URL,
        onLive: @escaping @Sendable @MainActor (Double) -> Void
    ) async throws -> Double {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: configuration.transferDuration)
        let measurementStart = start.advanced(by: configuration.warmupDuration)
        let transfer = SpeedTestTransfer(direction: direction, measurementStart: measurementStart, deadline: deadline)
        let sessionConfiguration = Self.transferSessionConfiguration(
            from: makeSessionConfiguration(),
            transferDuration: configuration.transferDuration
        )
        let session = URLSession(configuration: sessionConfiguration, delegate: transfer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // 只有整段落在预热之后的窗口才参与最终结果。
        let steadyElapsed = SpeedTestMath.seconds(configuration.warmupDuration) + SpeedTestThroughputWindow.span
        let windowRates = try await withThrowingTaskGroup(of: [Double].self) { group in
            for _ in 0..<(direction == .download ? 4 : 3) {
                group.addTask {
                    var uploadSize = 16 * 1024
                    var retry = TransferRetry()
                    while clock.now < deadline {
                        try Task.checkCancellation()
                        let requestStart = clock.now
                        do {
                            if direction == .download {
                                try await transfer.run(session.dataTask(with: Self.cacheBusted(url)))
                            } else {
                                var request = URLRequest(url: url)
                                request.httpMethod = "POST"
                                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                                try await transfer.run(session.uploadTask(with: request, from: Self.uploadPayload.prefix(uploadSize)))
                                uploadSize = SpeedTestMath.nextUploadSize(
                                    current: uploadSize,
                                    elapsed: SpeedTestMath.seconds(requestStart.duration(to: clock.now))
                                )
                            }
                            retry.succeeded()
                        } catch {
                            // 到期主动中止尾部请求是正常结束。
                            if clock.now >= deadline, let error = error as? URLError, error.code == .cancelled { return [] }
                            // 单路瞬时网络错误（非 HTTP 拒绝）原地重试一次；仍失败才让本轮失败。
                            if retry.consume(for: error, at: clock.now, before: deadline) {
                                if direction == .upload {
                                    uploadSize = max(16 * 1024, uploadSize / 2)
                                }
                                try? await clock.sleep(for: .milliseconds(100))
                                continue
                            }
                            throw error
                        }
                    }
                    return []
                }
            }
            // 截止任务独立于界面回调；主线程繁忙时也必须按时停止网络传输。
            group.addTask {
                try await clock.sleep(until: deadline)
                transfer.stop()
                return []
            }
            group.addTask {
                var window = SpeedTestThroughputWindow()
                var steadyRates: [Double] = []
                while clock.now < deadline {
                    try await clock.sleep(until: min(clock.now.advanced(by: .milliseconds(120)), deadline))
                    try Task.checkCancellation()
                    let sample = transfer.snapshot()
                    let elapsed = SpeedTestMath.seconds(start.duration(to: min(clock.now, deadline)))
                    if let live = window.append(bytes: sample.totalBytes, elapsed: elapsed) {
                        if elapsed >= steadyElapsed { steadyRates.append(live) }
                        await onLive(live) // 零速也是有效样本，必须送达界面。
                    }
                }
                return steadyRates
            }
            // next() 在首个错误出现时立即抛出，结构化并发负责取消、等待其余子任务。
            var rates: [Double] = []
            while let childRates = try await group.next() { rates += childRates }
            return rates
        }
        try Task.checkCancellation()
        let sample = transfer.snapshot()
        guard sample.hasAcceptedResponse, sample.measuredBytes > 0 else { throw SpeedTestError.noData }
        // 取稳定窗口速度的 90 分位：不被连接爬坡、请求间隙和偶发卡顿拉低，也挡住单次尖峰。
        if let rate = SpeedTestMath.percentile(windowRates, 0.9) {
            return rate
        }
        let elapsed = SpeedTestMath.seconds(measurementStart.duration(to: deadline))
        return SpeedTestMath.megabitsPerSecond(bytes: sample.measuredBytes, seconds: elapsed)
    }
}
