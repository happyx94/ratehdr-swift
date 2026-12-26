import Foundation
@_exported import RateHdr

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension RateLimitInfo {
    /// Parses the rate limit headers of a response. Foundation joins repeated header lines with
    /// `", "`. That is fine for `RateLimit` and `RateLimit-Policy`, which are lists, but a repeated
    /// unstructured header such as `Retry-After: 5` twice arrives as `5, 5` and is skipped. Use
    /// `parse(_:now:)` with name/value pairs if your transport keeps the lines apart.
    ///
    /// - Parameter now: when the response was received; relative values are resolved against it.
    public static func parse(_ response: HTTPURLResponse, now: Date = Date()) -> RateLimitInfo {
        var headers = [String: String]()
        for (k, v) in response.allHeaderFields {
            guard let name = k as? String else { continue }
            headers[name] = (v as? String) ?? "\(v)"
        }
        return parse(headers, now: now)
    }
}

extension HTTPURLResponse {
    /// The response's rate limit headers. Same as `RateLimitInfo.parse(self, now:)`.
    public func rateLimitInfo(now: Date = Date()) -> RateLimitInfo {
        RateLimitInfo.parse(self, now: now)
    }
}

/// Sends a request and retries responses with status 429 or 503, waiting as long as the response
/// headers ask (see ``RateLimitInfo/waitForRetry()``). When the headers give no wait, or say zero,
/// it uses capped exponential backoff with jitter.
///
/// Any request whose body can be sent again is retried, POST included: no body, or `httpBody`
/// data. Requests with an `httpBodyStream` are sent once. A 429 or 503 normally means the server did
/// not act on the request, but if a duplicate would hurt, send an idempotency key, narrow
/// ``retryOn``, or set ``maxRetries`` to 0. Errors thrown by the request are passed through as is.
///
/// Waits use `Task.sleep`, so cancelling the task ends a pending wait with `CancellationError`.
/// `URLRequest.timeoutInterval` covers each attempt, not the waits between them.
public struct RateLimitRetry: Sendable {
    /// Retries after the first attempt. Default 2; 0 disables retries. Negative values count as 0.
    public var maxRetries: Int
    /// Longest single wait. If the server asks for longer, the response is returned to the caller
    /// instead. Default one minute. Zero or less means the default.
    public var maxWait: Duration
    /// Decides whether a response should be retried. Default: status 429 or 503.
    public var retryOn: @Sendable (HTTPURLResponse) -> Bool
    /// Called before each wait with the request, the response being retried, the retry number
    /// starting at 1, and the wait.
    public var onWait: (@Sendable (URLRequest, HTTPURLResponse, Int, Duration) -> Void)?

    // Test hooks.
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public static let defaultMaxRetries = 2
    public static let defaultMaxWait = Duration.seconds(60)

    public init(
        maxRetries: Int = RateLimitRetry.defaultMaxRetries,
        maxWait: Duration = RateLimitRetry.defaultMaxWait,
        retryOn: @escaping @Sendable (HTTPURLResponse) -> Bool = { $0.statusCode == 429 || $0.statusCode == 503 },
        onWait: (@Sendable (URLRequest, HTTPURLResponse, Int, Duration) -> Void)? = nil
    ) {
        precondition(maxRetries >= 0, "maxRetries < 0")
        precondition(maxWait > .zero, "maxWait must be positive")
        self.maxRetries = maxRetries
        self.maxWait = maxWait
        self.retryOn = retryOn
        self.onWait = onWait
    }

    /// Sends `request` with `session`, retrying as described above. Non-HTTP responses throw
    /// `URLError(.badServerResponse)`.
    public func data(
        for request: URLRequest,
        session: URLSession = .shared,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> (Data, HTTPURLResponse) {
        try await send(request, isolation: isolation) { try await session.fetch($0) }
    }

    /// Sends `request` with your own transport, retrying as described above. `fetch` is called once
    /// per attempt.
    public func send(
        _ request: URLRequest,
        isolation: isolated (any Actor)? = #isolation,
        using fetch: (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        // The properties are public vars, so recheck what init checks: negative means none, a
        // non-positive maxWait means the default.
        let maxRetries = Swift.max(0, self.maxRetries)
        let maxWait = self.maxWait > .zero ? self.maxWait : Self.defaultMaxWait
        var attempt = 0
        while true {
            let (data, response) = try await fetch(request)
            guard attempt < maxRetries, request.httpBodyStream == nil, retryOn(response) else {
                return (data, response)
            }

            let info = RateLimitInfo.parse(response, now: now())
            let rw = info.retryWait()
            var wait: Duration
            if let rw, rw.stated, rw.wait > maxWait {
                // The server asked for longer than we are willing to wait.
                return (data, response)
            } else if let rw, rw.wait > .zero {
                wait = rw.wait + Self.smallJitter(rw.wait)
            } else {
                // No usable header, or a wait of zero (Retry-After: 0, a date or reset already
                // passed). Back off anyway so retries do not fire back to back.
                wait = Self.backoff(attempt)
            }
            if wait > maxWait { wait = maxWait }

            onWait?(request, response, attempt + 1, wait)
            try await sleep(wait)
            attempt += 1
        }
    }

    private static let baseDelay = Duration.milliseconds(500)
    private static let maxDelay = Duration.seconds(30)

    /// Delay before retry n+1 when the server gave none: base * 2^n capped at 30s, upper half
    /// jittered.
    static func backoff(_ n: Int) -> Duration {
        var d = maxDelay
        if n < 16 {
            let e = baseDelay * (1 << n)
            if e < d { d = e }
        }
        let half = nanos(d) / 2
        return .nanoseconds(half + Int64.random(in: 0...half))
    }

    /// Spreads out clients told to wait the same amount: up to 10% of d, at most one second.
    static func smallJitter(_ d: Duration) -> Duration {
        let j = min(nanos(d) / 10, 1_000_000_000)
        return j <= 0 ? .zero : .nanoseconds(Int64.random(in: 0...j))
    }

    private static func nanos(_ d: Duration) -> Int64 {
        let c = d.components
        let (s, o) = c.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if o { return Int64.max }
        let (t, o2) = s.addingReportingOverflow(c.attoseconds / 1_000_000_000)
        return o2 ? Int64.max : t
    }
}

/// Holds a URLSession task so a cancellation handler can reach it, even if it fires before the
/// task exists.
private final class TaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ t: URLSessionTask) {
        lock.lock()
        task = t
        let c = cancelled
        lock.unlock()
        if c { t.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let t = task
        lock.unlock()
        t?.cancel()
    }
}

extension URLSession {
    /// `data(for:)` built on the completion-handler API, which every Foundation has. Cancelling the
    /// Swift task cancels the request.
    fileprivate func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let handle = TaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), any Error>) in
                let task = dataTask(with: request) { data, response, error in
                    if let error {
                        c.resume(throwing: error)
                    } else if let http = response as? HTTPURLResponse {
                        c.resume(returning: (data ?? Data(), http))
                    } else {
                        c.resume(throwing: URLError(.badServerResponse))
                    }
                }
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }
}
