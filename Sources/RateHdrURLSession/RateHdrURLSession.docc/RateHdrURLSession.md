# ``RateHdrURLSession``

Retry 429 and 503 responses with URLSession, waiting as long as the server asks.

## Overview

RateHdrURLSession adds ``RateLimitRetry`` and a `rateLimitInfo()` method on `HTTPURLResponse`. It re-exports
`RateHdr`, so one import gives you both the parser and the retry helper.

```swift
import RateHdrURLSession

let retry = RateLimitRetry(
    maxRetries: 3,
    maxWait: .seconds(30),
    onWait: { _, response, attempt, wait in print("\(response.statusCode): retry \(attempt) in \(wait)") }
)
let (data, response) = try await retry.data(for: request, session: session)
let info = response.rateLimitInfo()
```

### How it waits

- It retries 429 and 503 by default. Pass `retryOn` to change that, for example to retry GitHub's 403 when
  `x-ratelimit-remaining` is 0.
- It waits what the headers say, using `RateLimitInfo.waitForRetry()`, plus up to 10% jitter (at most 1 second). If
  the server asks for more than `maxWait`, the response comes back to you instead.
- With no usable header it backs off exponentially from 500 ms, capped at 30 seconds and at `maxWait`.
- Waits use `Task.sleep`, so cancelling the task ends them with `CancellationError`.

### Bring your own transport

``RateLimitRetry/send(_:isolation:using:)`` runs the same loop around any closure that returns
`(Data, HTTPURLResponse)`, for example AsyncHTTPClient:

```swift
let (body, reply) = try await retry.send(request) { attempt in
    try await myTransport(attempt)
}
```

## Topics

### Retrying

- ``RateLimitRetry``
