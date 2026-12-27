# Changelog

## Unreleased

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
