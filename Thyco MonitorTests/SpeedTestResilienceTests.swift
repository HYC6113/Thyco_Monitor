import Foundation
import Testing
@testable import Thyco_Monitor

/// 测速失败排查的回归：传输超时晚于测量截止、瞬时连接错误可重试、代理冷启动延迟容忍。
@Suite(.serialized)
struct SpeedTestResilienceTests {
    @Test func transferSessionTimeoutsOutlastMeasurementDeadline() throws {
        for seconds in [2, 10, 16] {
            let config = SpeedTestEngine.transferSessionConfiguration(
                from: SpeedTestEngine.sessionConfiguration(), transferDuration: .seconds(seconds)
            )
            #expect(config.timeoutIntervalForRequest == Double(max(8, seconds + 3)))
            #expect(config.timeoutIntervalForResource == Double(max(12, seconds + 5)))
        }

        let seed = propertySeed(0x71AE)
        var rng = SeededGenerator(seed: seed)
        for iteration in 0..<propertyCaseCount(0x71AE) {
            let ms = rng.int(in: 1...120_000)
            let seconds = Double(ms) / 1000
            let session = URLSessionConfiguration.ephemeral
            let request = rng.double(in: 1...160)
            let resource = rng.double(in: 1...180)
            session.timeoutIntervalForRequest = request
            session.timeoutIntervalForResource = resource
            let result = SpeedTestEngine.transferSessionConfiguration(from: session, transferDuration: .milliseconds(ms))
            try #require(abs(result.timeoutIntervalForRequest - max(request, seconds + 3)) < 1e-9,
                         "seed=\(seed) iteration=\(iteration) ms=\(ms) request=\(request)")
            try #require(abs(result.timeoutIntervalForResource - max(resource, seconds + 5)) < 1e-9,
                         "seed=\(seed) iteration=\(iteration) ms=\(ms) resource=\(resource)")
        }
    }

    @Test func retryBudgetOnlyReopensAfterSuccessAndNeverAtDeadline() throws {
        let transient: [URLError.Code] = [
            .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable
        ]
        let terminal: [Error] = [
            URLError(.cancelled), URLError(.badURL), URLError(.secureConnectionFailed),
            SpeedTestError.httpStatus(403), SpeedTestError.httpStatus(503)
        ]
        let deadline = ContinuousClock.now
        let before = deadline.advanced(by: .nanoseconds(-1))
        for first in transient {
            for second in transient {
                var retry = SpeedTestEngine.TransferRetry()
                let initial = retry.consume(for: URLError(first), at: before, before: deadline)
                let consecutive = retry.consume(for: URLError(second), at: before, before: deadline)
                retry.succeeded()
                let recovered = retry.consume(for: URLError(second), at: before, before: deadline)
                try #require([initial, consecutive, recovered] == [true, false, true], "\(first), \(second)")
            }
            for time in [deadline, deadline.advanced(by: .nanoseconds(1))] {
                var retry = SpeedTestEngine.TransferRetry()
                let allowed = retry.consume(for: URLError(first), at: time, before: deadline)
                try #require(!allowed, "late retry \(first)")
            }
        }
        for error in terminal {
            var retry = SpeedTestEngine.TransferRetry()
            let allowed = retry.consume(for: error, at: before, before: deadline)
            try #require(!allowed, "unexpected retry \(error)")
        }
    }

    @Test func proxyLatencyProbeAllowsSlowFirstHandshake() async throws {
        DelayedFirstLatencyProtocolState.reset()
        let url = URL(string: "https://speed-test.invalid/slow-start")!
        let server = SpeedTestServer(
            name: "slow-start",
            sponsor: "",
            countryCode: "US",
            latencyURL: url,
            downloadURL: url,
            uploadURL: url
        )
        let candidates = SpeedTestCandidates(
            servers: [server],
            usesProxyRoute: true,
            fetchedAt: ContinuousClock.now
        )
        let suite = "SpeedTestResilienceTests.coldstart.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let engine = SpeedTestEngine(
            makeSessionConfiguration: {
                let session = URLSessionConfiguration.ephemeral
                session.protocolClasses = [DelayedFirstLatencyURLProtocol.self]
                // 非空代理字典让 usesProxyRoute 为 true；URLProtocol 会拦截请求，不会真的连代理。
                session.connectionProxyDictionary = [
                    "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 1
                ]
                session.timeoutIntervalForRequest = 8
                session.timeoutIntervalForResource = 12
                session.urlCache = nil
                return session
            },
            history: SpeedTestServerHistory(suiteName: suite)
        )

        let selection = try await engine.resolveServer(prefetched: candidates) { nil }
        #expect(selection.server.name == "slow-start")
    }

    @Test func singleTransientDownloadConnectionLossIsRetried() async throws {
        TransientDownloadProtocolState.reset()
        let url = URL(string: "https://speed-test.invalid/flaky-download")!
        let configuration = SpeedTestConfiguration(
            latencyURL: url,
            downloadURL: url,
            uploadURL: url,
            transferDuration: .milliseconds(1_400),
            warmupDuration: .milliseconds(150)
        )
        let engine = SpeedTestEngine(
            configuration: configuration,
            makeSessionConfiguration: {
                let session = URLSessionConfiguration.ephemeral
                session.protocolClasses = [TransientDownloadURLProtocol.self]
                session.timeoutIntervalForRequest = 8
                session.timeoutIntervalForResource = 12
                session.urlCache = nil
                return session
            }
        )

        let rate = try await engine.measureDownload { _ in }
        #expect(rate.isFinite && rate > 0)
        #expect(TransientDownloadProtocolState.failures == 1)
    }
}

private final class TransientDownloadProtocolState: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var failOnce = true
    nonisolated(unsafe) private static var failureCount = 0

    static var failures: Int { lock.withLock { failureCount } }

    static func reset() {
        lock.withLock {
            failOnce = true
            failureCount = 0
        }
    }

    static func claimFailure() -> Bool {
        lock.withLock {
            guard failOnce else { return false }
            failOnce = false
            failureCount += 1
            return true
        }
    }
}

private final class TransientDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    private let stateLock = NSLock()
    private var stopped = false
    private var timer: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if TransientDownloadProtocolState.claimFailure() {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/octet-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let source = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        source.schedule(deadline: .now(), repeating: .milliseconds(10))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stopped = self.stopped
            self.stateLock.unlock()
            guard !stopped else { return }
            self.client?.urlProtocol(self, didLoad: Data(count: 16 * 1_024))
        }
        stateLock.lock()
        timer = source
        stateLock.unlock()
        source.resume()
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        let source = timer
        timer = nil
        stateLock.unlock()
        source?.cancel()
    }
}

private final class DelayedFirstLatencyProtocolState: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var first = true

    static func reset() { lock.withLock { first = true } }

    static func claimFirst() -> Bool {
        lock.withLock {
            guard first else { return false }
            first = false
            return true
        }
    }
}

/// 第一次请求模拟代理冷启动握手：2.4 秒后才返回，超过直连 2 秒上限、低于代理 6 秒上限。
private final class DelayedFirstLatencyURLProtocol: URLProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var timer: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard DelayedFirstLatencyProtocolState.claimFirst() else {
            sendResponse()
            return
        }
        let source = DispatchSource.makeTimerSource(queue: .global())
        source.schedule(deadline: .now() + .milliseconds(2_400))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stopped = self.stopped
            self.lock.unlock()
            guard !stopped else { return }
            self.sendResponse()
        }
        lock.lock()
        timer = source
        lock.unlock()
        source.resume()
    }

    private func sendResponse() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        lock.lock()
        stopped = true
        timer?.cancel()
        timer = nil
        lock.unlock()
    }
}
