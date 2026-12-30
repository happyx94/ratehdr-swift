# Parsing headers

Turn a response's headers into limits and a wait time.

## Overview

### Parse

``RateLimitInfo`` takes headers as a name to value dictionary, a name to values dictionary, or a sequence of
name and value pairs. Names are matched case-insensitively.

```swift
let fromDictionary = RateLimitInfo.parse(["Retry-After": "5"])
let fromPairs = RateLimitInfo.parse([
    ("x-ratelimit-limit-tokens", "40000"),
    ("x-ratelimit-remaining-tokens", "0"),
    ("x-ratelimit-reset-tokens", "6m0s"),
])
```

### Read the limits

Each ``Limit`` has a name, a ``Kind``, and whatever counts the server sent. Numbers the server didn't send are nil.

```swift
for limit in fromPairs.limits {
    print(limit.scheme, limit.name, limit.remaining ?? -1, "of", limit.max ?? -1)
}
if let tokens = fromPairs.find(.tokens), let left = tokens.remaining, left < 1000 {
    // slow down before the server makes you
}
```

### Decide how long to wait

``RateLimitInfo/waitFor()`` uses `Retry-After` when present, otherwise the latest reset among limits with nothing
left. It returns nil when the headers don't say, so you can fall back to your own backoff.

``RateLimitInfo/waitForRetry()`` is for a response that already was a 429 or 503. When ``RateLimitInfo/waitFor()``
has no answer it uses the earliest future reset of any limit, since OpenAI often rejects without showing an empty
bucket.

```swift
let wait = fromPairs.waitForRetry() ?? .seconds(1)
try await Task.sleep(for: wait)
```

### Supported schemes

| Scheme | Headers |
| --- | --- |
| ``Scheme/retryAfter`` | `Retry-After`, `retry-after-ms` |
| ``Scheme/ietf`` | `RateLimit`, `RateLimit-Policy` |
| ``Scheme/ietfLegacy`` | `RateLimit-Limit`, `RateLimit-Remaining`, `RateLimit-Reset`, plus `RateLimit-Name`, `RateLimit-Observed` and `RateLimit-ResetTime` (GitLab) |
| ``Scheme/openAI`` | `x-ratelimit-{limit,remaining,reset}-{name}` |
| ``Scheme/anthropic`` | `anthropic-ratelimit-{name}-{limit,remaining,reset}` |
| ``Scheme/xRateLimit`` | `x-ratelimit-{limit,remaining,used,reset,resource}`, plus `x-ratelimit-reset-after` and `x-ratelimit-bucket` (Discord). On a 429, Discord's `x-ratelimit-global` and `x-ratelimit-scope` fill ``RateLimitInfo/global`` and ``RateLimitInfo/scope``. |
| ``Scheme/xRateLimitNamed`` | `x-ratelimit-{name}-{limit,remaining,reset}` (Linear) |
| ``Scheme/xRateLimitDashed`` | `x-rate-limit-{limit,remaining,reset}`, `x-app-limit-24hour-*`, `x-user-limit-24hour-*` (X), `x-rate-limit-interval` (Mapbox), a bare `x-rate-limit` (Zendesk) |
| ``Scheme/hubSpot`` | `X-HubSpot-RateLimit-{Max,Remaining,Interval-Milliseconds,Daily,Daily-Remaining}` |
| ``Scheme/shopify`` | `X-Shopify-Shop-Api-Call-Limit` (`32/40`) |
| ``Scheme/zendesk`` | `Zendesk-RateLimit-{endpoint}` (`total=100; remaining=99; resets=41`) |

One response often carries several schemes, so ``RateLimitInfo/source`` is a set.

A reset value without a unit is read by size: 1e12 and up is Unix milliseconds, 1e9 and up is Unix seconds, and
anything smaller is seconds from now. Absolute resets are compared with your clock, so clock skew shows up in the wait.
