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
