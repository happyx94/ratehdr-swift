# ratehdr-swift

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Fratehdr-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/happyx94/ratehdr-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Fratehdr-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/happyx94/ratehdr-swift)
[![CI](https://github.com/happyx94/ratehdr-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/happyx94/ratehdr-swift/actions/workflows/ci.yml)

Parse rate limit headers (Retry-After, IETF RateLimit, OpenAI, Anthropic, GitHub, GitLab, X, Linear,
HubSpot, Shopify, Discord, Reddit, Zendesk, Mapbox) in Swift, and retry 429s politely with URLSession.

Every API spells its limits differently: OpenAI sends `6m0s`, Anthropic sends an RFC 3339 time, GitHub
sends Unix seconds, OpenRouter sends Unix milliseconds, Cloudflare sends an IETF structured field.
`RateHdr` reads all of them into one shape and needs nothing but Foundation (only
FoundationEssentials on Linux). `RateHdrURLSession` adds a retry helper that waits the right amount of
time on 429 and 503.

Swift port of [ratehdr](https://github.com/happyx94/ratehdr) (Go),
[ratehdr](https://www.npmjs.com/package/ratehdr) (npm) and
[ratehdr-kotlin](https://github.com/happyx94/ratehdr-kotlin), with the same parsing rules and test cases.
The GitLab extras added in 0.3.0 are not in the Kotlin port yet.

```swift
.package(url: "https://github.com/happyx94/ratehdr-swift", from: "0.5.0")
```

Then add `RateHdr` (parser only) or `RateHdrURLSession` (parser plus retry, and it re-exports `RateHdr`)
to your target. Swift 6.0
or later, macOS 13, iOS 16, tvOS 16, watchOS 9, visionOS 1, or Linux. Android works too with the Swift SDK for
Android; CI runs the tests on an emulator with Swift 6.4 for each release.

## Parse

```swift
import RateHdrURLSession

let (data, response) = try await session.data(for: request)
let info = (response as! HTTPURLResponse).rateLimitInfo()
// or RateLimitInfo.parse(["retry-after": "5"]) with RateHdr alone,
// or RateLimitInfo.parse([("x-ratelimit-remaining-tokens", "0")]) for name/value pairs

for l in info.limits {
    print("\(l.scheme) \(l.name): \(l.remaining ?? -1) of \(l.max ?? -1) left, resets \(String(describing: l.reset))")
}
if let left = info.find(.tokens)?.remaining, left < 1000 {
    // slow down before the server makes you
}
if let wait = info.waitFor() {
    print("safe to retry in \(wait)")
}
```

`Limit` has `name`, `kind` (`requests`, `tokens`, `input_tokens`, `output_tokens`,
`concurrent_requests`, or the raw unit), `max`, `remaining`, `used`, `reset` (a `Date`) and `window`
(a `Duration`). Numbers the server did not send are nil.

`waitFor()` uses `Retry-After` when present, otherwise the latest reset among limits with nothing
remaining. It returns nil when the headers do not say, so you can fall back to your own backoff.
`waitForRetry()` is for a response that was already a 429 or 503: if `waitFor()` has no answer it uses
the earliest future reset of any limit, since OpenAI often rejects without showing an empty bucket.

## Retry with URLSession

```swift
let retry = RateLimitRetry(
    maxRetries: 3,             // default 2; 0 disables
    maxWait: .seconds(30),     // longer server waits are returned to you, not slept
    onWait: { req, resp, attempt, wait in print("\(resp.statusCode): retry \(attempt) in \(wait)") }
)
let (data, response) = try await retry.data(for: request, session: session)
```

- Retries 429 and 503 by default. Pass `retryOn` to change that (for example GitHub's 403 with
  `x-ratelimit-remaining: 0`).
- Waits what the headers say (`waitForRetry()`), plus up to 10% jitter (at most 1s). If `Retry-After`
  or an empty bucket asks for more than `maxWait`, the response is returned. A wait guessed from the
  earliest reset is capped at `maxWait` instead.
- With no usable header, or a wait of zero, it backs off exponentially from 500ms, capped at 30s and at
  `maxWait`, with jitter.
- Retries any request it can send again, POST included: no body or an `httpBody`. A request with an
  `httpBodyStream` is sent once. If a duplicate POST would be a problem, send an idempotency key,
  narrow `retryOn`, or set `maxRetries` to 0.
- Waits use `Task.sleep`, so cancelling the task ends them with `CancellationError`.
  `timeoutInterval` covers each attempt, not the waits.
- Errors from the request are passed through untouched.
- Using AsyncHTTPClient or your own transport? `retry.send(request) { req in ... }` runs the same loop
  around any closure that returns `(Data, HTTPURLResponse)`.

## Supported headers

| Scheme | Headers | Reset format | Docs |
| --- | --- | --- | --- |
| `.retryAfter` | `Retry-After`, `retry-after-ms` | seconds, HTTP-date, ms | [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110#section-10.2.3), [Azure OpenAI](https://learn.microsoft.com/en-us/azure/ai-foundry/openai/how-to/quota) |
| `.ietf` | `RateLimit`, `RateLimit-Policy` | seconds | [draft 12](https://www.ietf.org/archive/id/draft-ietf-httpapi-ratelimit-headers-12.html), [Cloudflare](https://developers.cloudflare.com/fundamentals/api/reference/limits/) |
| `.ietfLegacy` | `RateLimit-Limit`, `-Remaining`, `-Reset`, plus GitLab's `-Name`, `-Observed`, `-ResetTime` | seconds, Unix s (GitLab) | [draft 06](https://datatracker.ietf.org/doc/html/draft-ietf-httpapi-ratelimit-headers-06), [GitLab](https://docs.gitlab.com/administration/settings/user_and_ip_rate_limits/) |
| `.openAI` | `x-ratelimit-{limit,remaining,reset}-{name}` | `1s`, `6m0s`, `20ms`, or seconds | [OpenAI](https://developers.openai.com/api/docs/guides/rate-limits), [Azure OpenAI](https://learn.microsoft.com/en-us/azure/ai-foundry/openai/how-to/quota), [Groq](https://console.groq.com/docs/rate-limits), [Mistral](https://docs.mistral.ai/resources/known-limitations) |
| `.anthropic` | `anthropic-ratelimit-{name}-{limit,remaining,reset}`, `anthropic-priority-*`, `anthropic-fast-*` | RFC 3339 | [Anthropic](https://platform.claude.com/docs/en/api/rate-limits) |
| `.xRateLimit` | `x-ratelimit-{limit,remaining,used,reset,resource}`, plus Discord's `-reset-after` and `-bucket` (and `-global` and `-scope` on a 429, read into `global` and `scope`) | Unix s or ms, seconds (`-reset-after`) | [GitHub](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api), [OpenRouter](https://openrouter.ai/docs/api-reference/limits), [Discord](https://docs.discord.com/developers/topics/rate-limits), [Reddit](https://support.reddithelp.com/hc/en-us/articles/16160319875092-Reddit-Data-API-Wiki) |
| `.xRateLimitNamed` | `x-ratelimit-{name}-{limit,remaining,reset}` | Unix ms (Linear), or s | [Linear](https://linear.app/developers/rate-limiting) |
| `.xRateLimitDashed` | `x-rate-limit-{limit,remaining,reset}`, `x-app-limit-24hour-*`, `x-user-limit-24hour-*`, plus Mapbox's `-interval` and Zendesk's bare `x-rate-limit` | Unix s | [X](https://docs.x.com/x-api/fundamentals/rate-limits), [Mapbox](https://docs.mapbox.com/api/), [Zendesk](https://developer.zendesk.com/documentation/api-basics/best-practices/best-practices-for-avoiding-rate-limiting) |
| `.hubSpot` | `X-HubSpot-RateLimit-{Max,Remaining,Interval-Milliseconds}`, `-Daily`, `-Daily-Remaining` | none | [HubSpot](https://developers.hubspot.com/docs/developer-tooling/platform/usage-guidelines) |
| `.shopify` | `X-Shopify-Shop-Api-Call-Limit` (`32/40`) | none | [Shopify](https://shopify.dev/docs/api/admin-rest/usage/rate-limits) |
| `.zendesk` | `Zendesk-RateLimit-{endpoint}` (`total=100; remaining=99; resets=41`) | seconds | [Zendesk](https://developer.zendesk.com/api-reference/ticketing/tickets/tickets/) |

`info.source` is a set, since one response often carries several schemes (`Retry-After` plus
`x-ratelimit-*`).

### Notes

- **Reset values without a unit.** A bare number is read by size: 1e12 and up is Unix milliseconds,
  1e9 and up is Unix seconds, anything smaller is seconds from now. Values above 1e14 (Unix ms for the
  year 5138) are dropped, since they are likely microseconds or nanoseconds. Duration strings, RFC 3339
  and HTTP-dates are accepted in any reset header.
- **Two-digit years.** The old RFC 850 date form (`Sunday, 06-Nov-94 08:49:37 GMT`) reads its year
  the way RFC 9110 asks: the matching year no more than 50 years after `now`. So in 2026, `70` is 2070,
  not 1970.
- **Huge waits.** A wait longer than `Int64.max` nanoseconds (about 292 years) is clamped there, so the
  retry helper returns the response instead of sleeping.
- **IETF draft versions.** Draft 12 renamed the `RateLimit` parameters `r`/`t` to `a`/`w`. Both are
  read, because Cloudflare still sends `r`/`t`. Per the draft, a field that is not a valid structured
  field is ignored as a whole.
- **Anthropic** rounds token `remaining` to the nearest thousand, so 0 does not always mean empty. The
  undocumented `anthropic-ratelimit-unified-*` headers are skipped.
- **Linear** sends `requests`, `complexity` and, when one endpoint has its own limit,
  `endpoint-requests` buckets. `X-RateLimit-Endpoint-Name` and `X-Complexity` are not read. Other APIs
  that put the bucket name first are read the same way.
- **X**: the per-endpoint window (15 minutes on most endpoints) is named `default`, and the posting
  caps `app-24hour` and `user-24hour`. When the daily user cap is spent, `waitFor()` returns the time
  until it resets, which can be hours; `RateLimitRetry` hands that response back instead of sleeping
  past `maxWait`.
- **HubSpot** sends no reset time. The rolling window is `interval` (its `window` comes from
  `-Interval-Milliseconds`) and the daily cap is `daily`, which resets at midnight in the account's time
  zone. Search endpoints send none of these headers. The deprecated `-Secondly` pair is skipped.
- **GitLab** sends the draft 06 trio with a Unix-seconds reset, plus `RateLimit-Name` (used as the
  limit's `name`, for example `throttle_authenticated_api`) and `RateLimit-Observed` (`used`). It
  rounds `RateLimit-Limit` to a per-minute figure but counts `RateLimit-Remaining` against the real
  limit, so on a self-managed instance with a one-hour window the headers can say 120 max and 7150
  remaining. When `Observed` is sent and something remains, `max` is `remaining + used` instead.
  When `remaining` is 0 the real limit can't be recovered, so `max` stays the per-minute figure and
  `used` may be larger than it. Only the most restrictive throttle is reported, and
  per-action limits such as issue creation are not in these headers at all.
- **Shopify** REST reports a leaky bucket as `used/size`. `used` and `max` come from it and `remaining`
  is the difference. There is no reset time; the bucket drains at a rate set by the plan.
- **Discord** names each limit by `X-RateLimit-Bucket`. The bucket leaves out the route's top-level
  resource (channel, guild or webhook id), and routes with different ids can have separate limits, so
  key a queue on the bucket plus that id. `X-RateLimit-Reset-After` is read before the absolute
  `X-RateLimit-Reset`, so a wrong local clock doesn't change the wait. On a 429 Discord also sends
  `X-RateLimit-Scope` (`user`, `global` or `shared`), which fills `scope`, and on a global one
  `X-RateLimit-Global: true`. Either one sets `global`: pause every queue, not just this route's. A
  `shared` 429 comes from a per-resource limit and doesn't count toward Discord's invalid request limit.
  The JSON body's `retry_after` is more precise than `Retry-After` if you need sub-second waits.
- **Reddit** sends `X-Ratelimit-Used` and `-Remaining` but no limit, so `max` is their sum. Reddit
  calls all three values approximate. Whenever `x-ratelimit-limit` is missing or unreadable and both
  of the others are present, `max` is filled the same way.
- **Zendesk** sends the account limit twice: the `RateLimit-*` trio (`.ietfLegacy`) and `X-Rate-Limit`
  with `-Remaining` (`.xRateLimitDashed`, `max` from the bare header when `X-Rate-Limit-Limit` is
  absent). Some endpoints also send their own limit in `Zendesk-RateLimit-{endpoint}`, which becomes a
  `.zendesk` limit named after the endpoint (`tickets-index`, `tickets-update`, `search-index`).
- **Mapbox** sends `X-Rate-Limit-Interval` (always 60), which becomes `window`, and no remaining
  count.
- **Clock skew.** Absolute resets (Anthropic, GitHub, GitLab, OpenRouter, Linear, X, Mapbox) are compared
  with your clock.
- **Repeated headers.** The first non-empty value of an unstructured header wins and every `RateLimit`
  line is read. `HTTPURLResponse` (and some proxies) join repeated lines with `", "`, so
  `Retry-After: 5` sent twice arrives as `5, 5`. Those values are split back at the commas (HTTP dates
  stay whole) and the first non-empty piece is used. `RateLimit`, `RateLimit-Policy` and
  `RateLimit-Limit` are lists and are read whole.
- Header names are matched case-insensitively. Counts are `Int64` so they fit on every platform.

## License

Apache 2.0. Copyright 2026 Lu Labs (happyx94).
