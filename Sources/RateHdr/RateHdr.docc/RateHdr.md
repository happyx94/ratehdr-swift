# ``RateHdr``

Read rate limit headers from any API into one shape.

## Overview

Every API spells its limits differently. OpenAI sends `6m0s`, Anthropic sends an RFC 3339 time, GitHub sends Unix
seconds, OpenRouter sends Unix milliseconds and Cloudflare sends an IETF structured field. RateHdr reads all of them
into a ``RateLimitInfo`` and tells you how long to wait. It needs only Foundation (FoundationEssentials on Linux).

```swift
import RateHdr

let info = RateLimitInfo.parse(["retry-after": "5", "x-ratelimit-remaining-tokens": "0"])
if let wait = info.waitFor() {
    print("safe to retry in \(wait)")
}
```

To retry 429s with `URLSession`, use the `RateHdrURLSession` library from the same package. It re-exports RateHdr.

## Topics

### Essentials

- <doc:ParsingHeaders>
- ``RateLimitInfo``
- ``Limit``

### Describing limits

- ``Kind``
- ``Scheme``
