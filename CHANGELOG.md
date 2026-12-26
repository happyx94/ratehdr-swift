# Changelog

## 0.1.0

First release.

- `RateHdr`: `RateLimitInfo.parse` for name/value pairs and dictionaries. Reads `Retry-After`,
  `retry-after-ms`, IETF `RateLimit`/`RateLimit-Policy` (drafts 06 to 12), OpenAI style
  `x-ratelimit-*-{name}`, Anthropic and GitHub/OpenRouter `x-ratelimit-*` headers, with `waitFor()` and
  `waitForRetry()`.
- `RateHdrURLSession`: `RateLimitRetry` for 429 and 503, plus `HTTPURLResponse.rateLimitInfo()`.
- Same test cases as the Go, npm and Kotlin versions.
