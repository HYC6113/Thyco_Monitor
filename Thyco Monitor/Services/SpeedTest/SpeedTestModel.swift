import Foundation
import Observation

enum SpeedTestPhase: Equatable {
    case idle, latency, download, upload, finished, failed
}

enum NetworkIdentityState: Equatable {
    case loading, ready, failed
}

enum SpeedTestFailure: Equatable {
    case offline, timedOut, generic
}

/// 同一个实时样本同时驱动进度弧、中心读数和下方统计。nil 表示尚未收到首个样本，0 是有效读数。
struct SpeedTestReading {
    let fraction: Double
    let rate: (value: String, unit: String)

    init(megabits: Double) {
        fraction = SpeedTestMath.gaugeFraction(megabits: megabits)
        rate = SpeedTestMath.formatByteRate(megabits: megabits)
    }
}

@MainActor
@Observable
final class SpeedTestModel {
    private(set) var phase: SpeedTestPhase = .idle
    private(set) var liveSpeed: SpeedTestReading?
    private(set) var pingMilliseconds: Double?
    private(set) var jitterMilliseconds: Double?
    private(set) var downloadMegabits: Double?
    private(set) var uploadMegabits: Double?
    private(set) var livePing: Double?
    private(set) var failureReason: SpeedTestFailure?
    private(set) var info: PublicNetworkInfo?
    /// 最近一次测速选中的节点；新一轮选服完成前保留上一台，避免界面闪回。
    private(set) var server: SpeedTestServer?
    private(set) var identityState: NetworkIdentityState = .loading
    private(set) var isRefreshingIdentity = false

    var isRunning: Bool {
        switch phase {
        case .latency, .download, .upload: true
        case .idle, .finished, .failed: false
        }
    }

    private let engine: SpeedTestEngine
    private let fetchIdentity: @Sendable () async -> PublicNetworkInfo?
    @ObservationIgnored private var identityTask: Task<Void, Never>?
    @ObservationIgnored private var candidatesTask: Task<SpeedTestCandidates?, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    private var runID = UUID()
    /// 仅当前刷新成功的出口可用于选服；界面上的 info 可以继续展示上次结果。
    private var historyPublicIP: String?

    init(
        engine: SpeedTestEngine = SpeedTestEngine(),
        fetchIdentity: @escaping @Sendable () async -> PublicNetworkInfo? = { await NetworkIdentityService.fetch() }
    ) {
        self.engine = engine
        self.fetchIdentity = fetchIdentity
    }

    deinit {
        identityTask?.cancel()
        candidatesTask?.cancel()
        runTask?.cancel()
    }

    /// 面板打开时调用：刷新出口信息，同时预取节点目录，开测时不必再等最慢的目录请求。
    func prepare() {
        loadIdentity()
        candidatesTask?.cancel()
        candidatesTask = Task { [engine] in try? await engine.fetchCandidates() }
    }

    func loadIdentity() {
        identityTask?.cancel()
        historyPublicIP = nil
        if info == nil {
            identityState = .loading
        }
        isRefreshingIdentity = true
        identityTask = Task { [weak self, fetchIdentity] in
            let fetched = await fetchIdentity()
            guard let self, !Task.isCancelled else { return }
            self.isRefreshingIdentity = false
            self.identityTask = nil
            if let fetched {
                self.historyPublicIP = fetched.ip
                self.updateIdentity(with: fetched)
            } else if self.info == nil {
                self.identityState = .failed
            }
        }
    }

    func toggle() {
        if isRunning {
            stopRun()
        } else {
            begin()
        }
    }

    func clearServerHistory() {
        engine.clearServerHistory()
    }

    func shutdown() {
        identityTask?.cancel()
        identityTask = nil
        isRefreshingIdentity = false
        stopRun()
    }

    func applyPreviewFixture() {
        phase = .finished
        pingMilliseconds = 18
        jitterMilliseconds = 2.4
        downloadMegabits = 86.4
        uploadMegabits = 24.1
        identityState = .ready
        isRefreshingIdentity = false
        info = PublicNetworkInfo(
            ip: "203.0.113.8",
            countryCode: "CN",
            countryName: "China",
            region: "Shanghai",
            city: "Shanghai",
            timeZoneID: "Asia/Shanghai",
            isp: "China Telecom",
            asn: "4134",
            colo: "SHA"
        )
    }

    private func begin() {
        let id = UUID()
        runID = id
        // 与选服并行刷新出口信息，刚切换的系统代理不会继续显示旧出口，也不推迟测速开始。
        // 面板刚打开时的刷新仍在进行就沿用它，不从头再查一遍。
        if identityTask == nil {
            loadIdentity()
        }
        runTask?.cancel()
        pingMilliseconds = nil
        jitterMilliseconds = nil
        downloadMegabits = nil
        uploadMegabits = nil
        liveSpeed = nil
        livePing = nil
        failureReason = nil
        phase = .latency
        // 任务只持有本轮的引擎和预取。网络挂起期间允许最后一个面板释放模型并取消请求。
        runTask = Task { [weak self, engine, candidatesTask] in
            defer { if self?.runID == id { self?.runTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                // 预取仍在进行时等它完成，比重新请求目录更快。
                let prefetched = await candidatesTask?.value
                let selection = try await engine.resolveServer(prefetched: prefetched) { [weak self] in
                    await self?.historyPublicIP
                }
                guard self?.isCurrent(id) == true else { return }
                let server = selection.server
                self?.server = server

                let latency = try await engine.measureLatency(url: server.latencyURL) { [weak self] latest in
                    guard let self, self.isCurrent(id) else { return }
                    self.livePing = latest
                }
                guard self?.isCurrent(id) == true else { return }
                self?.pingMilliseconds = latency.pingMilliseconds
                self?.jitterMilliseconds = latency.jitterMilliseconds
                self?.livePing = nil

                let updateSpeed: @MainActor @Sendable (Double) -> Void = { [weak self] live in
                    guard let self, self.isCurrent(id) else { return }
                    self.liveSpeed = SpeedTestReading(megabits: live)
                }
                self?.phase = .download
                let down = try await engine.measureDownload(from: server.downloadURL, onLive: updateSpeed)
                guard self?.isCurrent(id) == true else { return }
                engine.recordDownload(down, for: selection)
                self?.downloadMegabits = down

                self?.phase = .upload
                self?.liveSpeed = nil
                let up = try await engine.measureUpload(to: server.uploadURL, onLive: updateSpeed)
                guard self?.isCurrent(id) == true else { return }
                self?.uploadMegabits = up
                self?.phase = .finished
                self?.liveSpeed = nil
            } catch {
                guard self?.isCurrent(id) == true else { return }
                self?.phase = .failed
                self?.liveSpeed = nil
                self?.failureReason = Self.failureReason(for: error)
            }
        }
    }

    private func stopRun() {
        runID = UUID()
        runTask?.cancel()
        runTask = nil
        // run 可能正等待面板打开时预取的目录；取消它才能真正中断正在进行的目录请求。
        candidatesTask?.cancel()
        candidatesTask = nil
        guard isRunning else { return }
        phase = .idle
        liveSpeed = nil
        livePing = nil
    }

    private func isCurrent(_ id: UUID) -> Bool {
        runID == id && !Task.isCancelled
    }

    private func updateIdentity(with incoming: PublicNetworkInfo) {
        if let existing = info {
            // 新出口替换旧出口；只有 IP 一致时才保留旧字段。
            info = incoming.fillingGaps(from: existing)
        } else {
            info = incoming
        }
        if info?.hasContent == true {
            identityState = .ready
        }
    }

    private static func failureReason(for error: Error) -> SpeedTestFailure {
        guard let urlError = error as? URLError else {
            return .generic
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return .offline
        case .timedOut:
            return .timedOut
        default:
            return .generic
        }
    }
}
