# Changelog

## Unreleased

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
