import Foundation
import Testing
@testable import Thyco_Monitor

@Suite(.serialized)
struct SpeedTestLifecycleTests {
    @MainActor
    @Test func stopDuringCandidatePrefetchCancelsDirectoryRequest() async throws {
        let counters = PendingDirectoryURLProtocol.counters
        counters.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingDirectoryURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        configuration.urlCache = nil
        let engine = SpeedTestEngine(
            makeSessionConfiguration: { configuration }
        )
        let model = SpeedTestModel(engine: engine) {
            PublicNetworkInfo(ip: "203.0.113.8")
        }
        defer { model.shutdown() }

        model.prepare()
        try await waitUntil(timeout: .seconds(1)) { counters.started > 0 }
        model.toggle()
        #expect(model.isRunning)
        // 让 run 真正进入等待候选目录的挂起点，再点击停止。
        try await Task.sleep(for: .milliseconds(40))
        model.toggle()

        #expect(!model.isRunning)
        #expect(model.phase == .idle)
        try await waitUntil(timeout: .milliseconds(500)) { counters.stopped > 0 }
    }

    @MainActor
    @Test func abandoningModelCancelsEveryOutstandingRequest() async throws {
        let counters = PendingDirectoryURLProtocol.counters
        for startRun in [false, true] {
            counters.reset()
            let engine = SpeedTestEngine(makeSessionConfiguration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [PendingDirectoryURLProtocol.self]
                return config
            })
            var owner: SpeedTestModel? = SpeedTestModel(engine: engine) { nil }
            weak var released: SpeedTestModel?
            released = owner
            owner?.prepare()
            if startRun { owner?.toggle() }
            try await waitUntil(timeout: .seconds(2)) { counters.started > 0 }
            owner = nil
            defer { released?.shutdown() }
            try await waitUntil(timeout: .seconds(2)) {
                released == nil && counters.stopped == counters.started
            }
            #expect(released == nil, "startedRun=\(startRun)")
            #expect(counters.stopped == counters.started, "startedRun=\(startRun)")
        }
    }

    @Test func stoppedTransferRejectsLateBytesFromConcurrentCallbacks() throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://speed-test.invalid/late")!)
        let seed = propertySeed(0xD0A1)
        var rng = SeededGenerator(seed: seed)
        let count = min(250, propertyCaseCount(0xD0A1))
        for iteration in 0..<count {
            let direction: SpeedTestTransfer.Direction = rng.bool() ? .upload : .download
            let now = ContinuousClock.now
            let transfer = SpeedTestTransfer(direction: direction, measurementStart: now, deadline: now + .seconds(60))
            let stopAt = rng.int(in: 0...15)
            let send: @Sendable (Int) -> Void = { size in
                transfer.urlSession(session, dataTask: task, didReceive: Data(count: size))
                transfer.urlSession(session, task: task, didSendBodyData: Int64(size), totalBytesSent: 0,
                                    totalBytesExpectedToSend: 0)
            }
            send(1)
            DispatchQueue.concurrentPerform(iterations: 16) { i in
                if i == stopAt { transfer.stop() } else { send(i + 1) }
            }
            let stopped = transfer.snapshot()
            DispatchQueue.concurrentPerform(iterations: 16) { i in
                if i.isMultiple(of: 3) { transfer.stop() }
                send(i + 1)
            }
            let end = transfer.snapshot()
            try #require(stopped.totalBytes >= 1 && stopped.totalBytes == stopped.measuredBytes)
            try #require(end.totalBytes == stopped.totalBytes && end.measuredBytes == stopped.measuredBytes,
                         "seed=\(seed) iteration=\(iteration) stopAt=\(stopAt)")
        }
    }

    @MainActor
    private func waitUntil(
        timeout: Duration,
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("condition timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class PendingDirectoryCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var startedCount = 0
    private var stoppedCount = 0

    var started: Int { lock.withLock { startedCount } }
    var stopped: Int { lock.withLock { stoppedCount } }

    func reset() {
        lock.withLock {
            startedCount = 0
            stoppedCount = 0
        }
    }

    func markStarted() { lock.withLock { startedCount += 1 } }
    func markStopped() { lock.withLock { stoppedCount += 1 } }
}

private final class PendingDirectoryURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // 始终不响应：只有请求被取消时 URLSession 才会调用 stopLoading。
        PendingDirectoryURLProtocol.counters.markStarted()
    }

    override func stopLoading() {
        PendingDirectoryURLProtocol.counters.markStopped()
    }

    static let counters = PendingDirectoryCounters()
}
