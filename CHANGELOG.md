# Changelog

## 0.5.0

The same as Go ratehdr v0.5.0 and npm 0.5.0.

- Discord: on a 429, `X-RateLimit-Global` and `X-RateLimit-Scope` are read into the new `RateLimitInfo`
  fields `global` and `scope`. `global` is true when either header says the limit is global; then pause
  every queue. They add no limit and no scheme.
- `RateLimitInfo.init` takes optional `global` and `scope` arguments, so existing calls still
  compile.
- `RateLimitInfo.description` now ends with `global` and `scope`.

## 0.4.0

The same as Go ratehdr v0.4.0 and npm 0.4.0.

Breaking:

- Discord limits are named by `X-RateLimit-Bucket` instead of `default`.
- `Scheme` gains `.zendesk`. A `switch` over `Scheme` without `default` stops compiling until it
  handles it.
- `max` is now filled for responses with `x-ratelimit-used` and `-remaining` but no readable
  `-limit`, where it was nil.
- A response with only a bare `X-Rate-Limit` header now yields a `.xRateLimitDashed` limit.

Changes:

- Discord: `X-RateLimit-Bucket` becomes the limit's `name`. Pair it with the route's channel,
  guild or webhook id to key a queue. `X-RateLimit-Reset-After` was already preferred over
  `X-RateLimit-Reset`.
- Reddit, and any API that sends `x-ratelimit-used` and `-remaining` without `-limit`: `max` is
  `used + remaining`.
- Zendesk: the per-endpoint `Zendesk-RateLimit-{endpoint}` headers (`total=100; remaining=99;
  resets=41`) are read. New case `Scheme.zendesk`, with the endpoint as the name. The bare `X-Rate-Limit`
  account limit fills `max` of the `.xRateLimitDashed` limit when `X-Rate-Limit-Limit` is absent.
- Mapbox: `X-Rate-Limit-Interval` fills `window`.

## 0.3.0

The same as Go ratehdr v0.3.0 and npm 0.3.0.

- GitLab: `RateLimit-Name` becomes the limit's `name` (it was always `default`), `RateLimit-Observed`
  fills `used`, and `RateLimit-ResetTime` is used when `RateLimit-Reset` is missing or
  unparsable.
- GitLab rounds `RateLimit-Limit` to a per-minute figure while `RateLimit-Remaining` counts against
  the real limit. With a window other than one minute, `max` was wrong (120 max, 7150 remaining on
  self-managed defaults). When `RateLimit-Observed` is sent and something remains, `max` is now
  `remaining + used`.
- Servers that send only `RateLimit-Limit`, `-Remaining` and `-Reset` parse exactly as before. Code
  that matched a GitLab limit by the name `default` needs the throttle name now. No new `Scheme`
  cases.

## 0.2.0

New header families, the same as the Go and npm versions. Limits that parsed before still parse the
same way.

- Linear: `x-ratelimit-{name}-{limit,remaining,reset}` with the bucket name first (`requests`,
  `complexity`, `endpoint-requests`), resets in Unix milliseconds. New scheme `.xRateLimitNamed`.
  Other APIs that put the bucket name first are read the same way.
- X API: `x-rate-limit-{limit,remaining,reset}` plus the 24-hour `x-app-limit-24hour-*` and
  `x-user-limit-24hour-*` caps on posting endpoints. New scheme `.xRateLimitDashed`.
- HubSpot: `X-HubSpot-RateLimit-Max`, `-Remaining` and `-Interval-Milliseconds` as the `interval`
  limit, `-Daily` and `-Daily-Remaining` as `daily`. New scheme `.hubSpot`.
- Shopify REST: `X-Shopify-Shop-Api-Call-Limit` (`32/40`) with `used`, `max` and `remaining`. New
  scheme `.shopify`.
- Before this release all four were dropped, so `waitFor()` on a successful response could miss an
  empty X daily cap or Linear endpoint limit.
- Values of the new headers joined with `", "` by `HTTPURLResponse` are split back like the others.
- `Scheme` has four new cases. A `switch` over `Scheme` without a `default` needs the new cases
  added.

### Also in this release

- CI runs the tests on an Android emulator (x86_64, API 28, Swift 6.4.4). Before, Android was
  build only.
- The Android test build treats warnings as errors too.
- The Android job boots a fresh emulator each run instead of restoring a cached snapshot, which
  had started to hang or fail before the tests ran.
- The Android emulator tests moved out of CI into their own workflow that runs on release tags and
  by hand, and the emulator boot is retried up to three times. CI still builds the library and the
  tests for Android on every push and PR.

## 0.1.2

- RFC 850 dates (`Sunday, 06-Nov-94 08:49:37 GMT`) in `Retry-After` and reset headers now read the
  two-digit year the way RFC 9110 asks: the one matching year no more than 50 years after the `now`
  passed to `parse`, and less than 50 years before it. Before, a fixed 1969 pivot was used, so in 2026
  a year like `70` was read as 1970 instead of 2070. The other two date forms are unchanged. Same fix
  as the Go and npm versions.
- DocC catalog with a getting started article and grouped API pages, for the hosted docs on Swift Package Index.
- Doc comment fixes so the docs build without warnings.

## 0.1.1

- Headers sent more than once are read again. `HTTPURLResponse` (and some proxies) join them with
  `", "`, which turned `Retry-After: 5` sent twice into `5, 5`, and the value was skipped. Rate limit
  headers are now split back at the commas (HTTP dates stay whole) and the first non-empty piece is
  used. `RateLimit`, `RateLimit-Policy` and `RateLimit-Limit` are still read whole.
- `RateLimit-Reset` accepts an HTTP date, as the README already said.

## 0.1.0

First release.

- `RateHdr`: `RateLimitInfo.parse` for name/value pairs and dictionaries. Reads `Retry-After`,
  `retry-after-ms`, IETF `RateLimit`/`RateLimit-Policy` (drafts 06 to 12), OpenAI style
  `x-ratelimit-*-{name}`, Anthropic and GitHub/OpenRouter `x-ratelimit-*` headers, with `waitFor()` and
  `waitForRetry()`.
- `RateHdrURLSession`: `RateLimitRetry` for 429 and 503, plus `HTTPURLResponse.rateLimitInfo()`.
- Same test cases as the Go, npm and Kotlin versions.
