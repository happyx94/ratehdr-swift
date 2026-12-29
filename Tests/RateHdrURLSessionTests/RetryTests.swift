import Foundation
import XCTest

@testable import RateHdrURLSession

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private let NOW = Date(timeIntervalSince1970: 1_797_905_700)
private let url = URL(string: "https://api.example.com/v1/things")!

private func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

/// Serves canned responses in order and records the sleeps.
private actor Script {
    var responses: [HTTPURLResponse]
    var calls = 0
    var sleeps: [Duration] = []

    init(_ r: [HTTPURLResponse]) { responses = r }

    func next() -> HTTPURLResponse {
        calls += 1
        return responses.count > 1 ? responses.removeFirst() : responses[0]
    }

    func slept(_ d: Duration) { sleeps.append(d) }
}

private func retrier(_ script: Script, _ configure: (inout RateLimitRetry) -> Void = { _ in }) -> RateLimitRetry {
    var r = RateLimitRetry()
    r.now = { NOW }
    r.sleep = { d in await script.slept(d) }
    configure(&r)
    return r
}

private func sendScripted(_ r: RateLimitRetry, _ script: Script, _ req: URLRequest = URLRequest(url: url)) async throws -> Int {
    let (_, resp) = try await r.send(req) { _ in (Data(), await script.next()) }
    return resp.statusCode
}

final class RetryTests: XCTestCase {
    func testRetriesWithRetryAfter() async throws {
        let s = Script([response(429, ["Retry-After": "2"]), response(200)])
        let status = try await sendScripted(retrier(s), s)
        XCTAssertEqual(status, 200)
        let calls = await s.calls
        let sleeps = await s.sleeps
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(sleeps.count, 1)
        // 2s plus up to 10% jitter.
        XCTAssertGreaterThanOrEqual(sleeps[0], .seconds(2))
        XCTAssertLessThanOrEqual(sleeps[0], .milliseconds(2200))
    }

    func testGivesUpAfterMaxRetries() async throws {
        let s = Script([response(503, ["Retry-After": "1"])])
        let status = try await sendScripted(retrier(s), s)
        XCTAssertEqual(status, 503)
        let calls = await s.calls
        XCTAssertEqual(calls, 3) // first try plus 2 retries
    }

    func testMaxRetriesZeroDisables() async throws {
        let s = Script([response(429, ["Retry-After": "1"])])
        let status = try await sendScripted(retrier(s) { $0.maxRetries = 0 }, s)
        XCTAssertEqual(status, 429)
        let calls = await s.calls
        XCTAssertEqual(calls, 1)
    }

    func testStatedWaitOverMaxIsReturned() async throws {
        let s = Script([response(429, ["Retry-After": "120"]), response(200)])
        let status = try await sendScripted(retrier(s) { $0.maxWait = .seconds(30) }, s)
        XCTAssertEqual(status, 429)
        let sleeps = await s.sleeps
        XCTAssertEqual(sleeps, [])
    }

    func testXDailyCapIsReturned() async throws {
        // X's user cap is spent for hours and there is no Retry-After: the response comes back
        // instead of a long sleep.
        let s = Script([
            response(429, [
                "x-rate-limit-limit": "100",
                "x-rate-limit-remaining": "99",
                "x-rate-limit-reset": String(Int64(NOW.timeIntervalSince1970) + 15 * 60),
                "x-user-limit-24hour-limit": "100",
                "x-user-limit-24hour-remaining": "0",
                "x-user-limit-24hour-reset": String(Int64(NOW.timeIntervalSince1970) + 5 * 3600),
            ]),
            response(200),
        ])
        let status = try await sendScripted(retrier(s) { $0.maxWait = .seconds(30) }, s)
        XCTAssertEqual(status, 429)
        let calls = await s.calls
        let sleeps = await s.sleeps
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(sleeps, [])
    }

    func testGuessedWaitIsCappedAtMaxWait() async throws {
        // OpenAI style: rejected without an empty bucket, so the wait comes from the earliest reset.
        let s = Script([
            response(429, ["x-ratelimit-remaining-tokens": "10", "x-ratelimit-reset-tokens": "6m0s"]), response(200),
        ])
        let status = try await sendScripted(retrier(s) { $0.maxWait = .seconds(5) }, s)
        XCTAssertEqual(status, 200)
        let sleeps = await s.sleeps
        XCTAssertEqual(sleeps, [.seconds(5)])
    }

    func testBackoffWithoutHeaders() async throws {
        let s = Script([response(503), response(503), response(200)])
        let status = try await sendScripted(retrier(s), s)
        XCTAssertEqual(status, 200)
        let sleeps = await s.sleeps
        XCTAssertEqual(sleeps.count, 2)
        XCTAssertTrue((Duration.milliseconds(250)...Duration.milliseconds(500)).contains(sleeps[0]), "\(sleeps[0])")
        XCTAssertTrue((Duration.milliseconds(500)...Duration.milliseconds(1000)).contains(sleeps[1]), "\(sleeps[1])")
    }

    func testZeroRetryAfterStillBacksOff() async throws {
        let s = Script([response(429, ["Retry-After": "0"]), response(200)])
        _ = try await sendScripted(retrier(s), s)
        let sleeps = await s.sleeps
        XCTAssertEqual(sleeps.count, 1)
        XCTAssertGreaterThan(sleeps[0], .zero)
    }

    func testOtherStatusesPassThrough() async throws {
        let s = Script([response(500, ["Retry-After": "1"])])
        let status = try await sendScripted(retrier(s), s)
        XCTAssertEqual(status, 500)
        let calls = await s.calls
        XCTAssertEqual(calls, 1)
    }

    func testCustomRetryOn() async throws {
        // GitHub signals an empty bucket with 403.
        let s = Script([
            response(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1797905703"]), response(200),
        ])
        let r = retrier(s) {
            $0.retryOn = { $0.statusCode == 403 && $0.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" }
        }
        let status = try await sendScripted(r, s)
        XCTAssertEqual(status, 200)
        let sleeps = await s.sleeps
        XCTAssertGreaterThanOrEqual(sleeps[0], .seconds(3))
        XCTAssertLessThanOrEqual(sleeps[0], .milliseconds(3300))
    }

    func testStreamBodyIsNotRetried() async throws {
        let s = Script([response(429, ["Retry-After": "1"]), response(200)])
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBodyStream = InputStream(data: Data("x".utf8))
        let status = try await sendScripted(retrier(s), s, req)
        XCTAssertEqual(status, 429)
    }

    func testDataBodyIsRetried() async throws {
        let s = Script([response(429, ["Retry-After": "1"]), response(200)])
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = Data("x".utf8)
        let status = try await sendScripted(retrier(s), s, req)
        XCTAssertEqual(status, 200)
    }

    func testOnWaitIsCalled() async throws {
        let s = Script([response(429, ["Retry-After": "1"]), response(200)])
        let seen = Seen()
        let r = retrier(s) { $0.onWait = { _, resp, retry, wait in seen.add("\(resp.statusCode) \(retry) \(wait >= .seconds(1))") } }
        _ = try await sendScripted(r, s)
        XCTAssertEqual(seen.all, ["429 1 true"])
    }

    func testCancellationStopsTheWait() async throws {
        let r = RateLimitRetry(maxWait: .seconds(60))
        let task = Task {
            try await r.send(URLRequest(url: url)) { _ in (Data(), response(429, ["Retry-After": "30"])) }
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
    }

    func testSettingsAreRecheckedInSend() async throws {
        let s = Script([response(429, ["Retry-After": "120"]), response(200)])
        let status = try await sendScripted(retrier(s) { $0.maxWait = .zero; $0.maxRetries = -1 }, s)
        XCTAssertEqual(status, 429)
        let calls = await s.calls
        XCTAssertEqual(calls, 1)
    }

    func testCallableFromAnActorWithCapturedState() async throws {
        let calls = try await MainActorCaller().run()
        XCTAssertEqual(calls, 1)
    }

    func testResponseExtension() {
        let info = response(429, ["retry-after": "4", "x-ratelimit-remaining-requests": "0"]).rateLimitInfo(now: NOW)
        XCTAssertEqual(info.retryAfter, .seconds(4))
        XCTAssertEqual(info.limits.first?.remaining, 0)
    }

    func testResponseExtensionJoinedValues() {
        let info = response(429, ["Retry-After": "4, 4"]).rateLimitInfo(now: NOW)
        XCTAssertEqual(info.retryAfter, .seconds(4))
    }

    func testBackoffAndJitterBounds() {
        for n in 0..<40 {
            let b = RateLimitRetry.backoff(n)
            XCTAssertLessThanOrEqual(b, .seconds(30))
            XCTAssertGreaterThanOrEqual(b, .milliseconds(250))
        }
        XCTAssertEqual(RateLimitRetry.smallJitter(.zero), .zero)
        XCTAssertLessThanOrEqual(RateLimitRetry.smallJitter(.seconds(1000)), .seconds(1))
        XCTAssertLessThanOrEqual(RateLimitRetry.smallJitter(.nanoseconds(Int64.max)), .seconds(1))
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) {
        lock.lock()
        items.append(s)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// Calls `send` from the main actor with a closure that touches main-actor state.
@MainActor
private final class MainActorCaller {
    var calls = 0

    func run() async throws -> Int {
        let r = RateLimitRetry(maxRetries: 0)
        let (_, resp) = try await r.send(URLRequest(url: url)) { _ in
            self.calls += 1
            return (Data(), response(200))
        }
        precondition(resp.statusCode == 200)
        return calls
    }
}
