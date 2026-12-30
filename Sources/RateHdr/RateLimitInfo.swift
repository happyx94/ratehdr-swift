#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A header family. ``RateLimitInfo/source`` holds the schemes that matched.
public enum Scheme: Int, Sendable, Hashable, CaseIterable, Comparable, CustomStringConvertible {
    /// `Retry-After` or `retry-after-ms`.
    case retryAfter
    /// The structured `RateLimit` / `RateLimit-Policy` pair.
    case ietf
    /// The older `RateLimit-Limit` / `-Remaining` / `-Reset` trio.
    case ietfLegacy
    /// `x-ratelimit-{limit,remaining,reset}-{name}`, also used by Azure OpenAI, Groq and Mistral.
    case openAI
    /// `anthropic-*-{limit,remaining,reset}`.
    case anthropic
    /// `x-ratelimit-{limit,remaining,reset}` without a suffix, used by GitHub, OpenRouter,
    /// Discord (with `-reset-after` and `-bucket`) and Reddit.
    case xRateLimit
    /// `x-ratelimit-{name}-{limit,remaining,reset}`, with the bucket name before the field (Linear).
    case xRateLimitNamed
    /// `x-rate-limit-{limit,remaining,reset}` plus the X API's `x-app-limit-24hour-*` and
    /// `x-user-limit-24hour-*` families, Mapbox's `x-rate-limit-interval` and Zendesk's bare `x-rate-limit`.
    case xRateLimitDashed
    /// HubSpot's `x-hubspot-ratelimit-*` headers.
    case hubSpot
    /// Shopify's `x-shopify-shop-api-call-limit` (`32/40`).
    case shopify
    /// Zendesk's per-endpoint `zendesk-ratelimit-{endpoint}` (`total=100; remaining=99; resets=41`).
    case zendesk

    /// Short name, such as `openai` or `x-ratelimit`.
    public var label: String {
        switch self {
        case .retryAfter: "retry-after"
        case .ietf: "ietf"
        case .ietfLegacy: "ietf-legacy"
        case .openAI: "openai"
        case .anthropic: "anthropic"
        case .xRateLimit: "x-ratelimit"
        case .xRateLimitNamed: "x-ratelimit-named"
        case .xRateLimitDashed: "x-rate-limit"
        case .hubSpot: "hubspot"
        case .shopify: "shopify"
        case .zendesk: "zendesk"
        }
    }

    public var description: String { label }

    public static func < (a: Scheme, b: Scheme) -> Bool { a.rawValue < b.rawValue }
}

/// What a limit counts. The constants cover the common values. Other values are passed through in
/// lower case with `-` replaced by `_`, for example the IETF quota unit `content_bytes`. Values are
/// compared as is, so use lower case when you build one.
public struct Kind: RawRepresentable, Sendable, Hashable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public var description: String { rawValue }

    public static let requests = Kind("requests")
    public static let tokens = Kind("tokens")
    public static let inputTokens = Kind("input_tokens")
    public static let outputTokens = Kind("output_tokens")
    /// The IETF `concurrent-requests` quota unit: a cap on requests in flight, not a count per window.
    public static let concurrentRequests = Kind("concurrent_requests")
}

/// One rate limit bucket reported by the server. Numbers the server did not send are nil.
public struct Limit: Sendable, Hashable, CustomStringConvertible {
    /// Identifies the bucket within its scheme: `requests`, `project-tokens`, `priority-input-tokens`,
    /// an IETF policy name, a GitLab throttle, a GitHub resource such as `core`, or a fixed name such
    /// as `default`, `interval`, `daily` or `user-24hour`. Never empty.
    public var name: String
    /// What the bucket counts.
    public var kind: Kind
    /// The header family this limit came from.
    public var scheme: Scheme
    /// Size of the bucket (`x-ratelimit-limit`, `q`, and so on).
    public var max: Int64?
    public var remaining: Int64?
    /// Only sent by some APIs (`x-ratelimit-used` on GitHub, Shopify's call limit, GitLab's
    /// `RateLimit-Observed`).
    public var used: Int64?
    /// When the bucket is expected to be full again, or for IETF `RateLimit` the end of the
    /// effective window.
    public var reset: Date?
    /// Length of the quota window, if the server says so.
    public var window: Duration?

    public init(
        name: String,
        kind: Kind,
        scheme: Scheme,
        max: Int64? = nil,
        remaining: Int64? = nil,
        used: Int64? = nil,
        reset: Date? = nil,
        window: Duration? = nil
    ) {
        self.name = name
        self.kind = kind
        self.scheme = scheme
        self.max = max
        self.remaining = remaining
        self.used = used
        self.reset = reset
        self.window = window
    }

    /// True when the server says nothing is left in this bucket.
    public var isExhausted: Bool { remaining == 0 }

    public var description: String {
        func s<T>(_ v: T?) -> String { v.map { "\($0)" } ?? "nil" }
        return "Limit(name: \(name), kind: \(kind), scheme: \(scheme), max: \(s(max)), remaining: \(s(remaining)), "
            + "used: \(s(used)), reset: \(s(reset)), window: \(s(window)))"
    }
}

/// Rate limit headers parsed into one shape. Parsing never fails: unknown or malformed values are
/// skipped.
public struct RateLimitInfo: Sendable, Hashable, CustomStringConvertible {
    /// The time passed to `parse`. Relative values are resolved against it.
    public let at: Date
    /// The schemes that matched at least one header.
    public let source: Set<Scheme>
    /// Sorted by scheme, then name.
    public let limits: [Limit]
    /// The delay the server asked for, or nil. A `Retry-After` date in the past gives zero. Waits
    /// longer than `Int64.max` nanoseconds (about 292 years) are clamped there, here and in
    /// ``waitFor()`` and ``waitForRetry()``.
    public let retryAfter: Duration?
    /// True when the server says a 429 came from a limit on all of the caller's requests, not one
    /// route: Discord's `X-RateLimit-Global: true` or `X-RateLimit-Scope: global`. Pause every
    /// queue, not just the one for this route.
    public let global: Bool
    /// Discord's `X-RateLimit-Scope` in lower case, sent only on a 429: `user` (a per-route limit for
    /// this bot or user), `global` (the caller's limit across all routes) or `shared` (a limit on the resource,
    /// which doesn't count toward Discord's invalid request limit). Nil when not sent.
    public let scope: String?

    /// Builds a value directly, for example to test code that reacts to rate limits. `parse` is the
    /// usual way to get one.
    public init(
        at: Date, source: Set<Scheme>, limits: [Limit], retryAfter: Duration?, global: Bool = false,
        scope: String? = nil
    ) {
        self.at = at
        self.source = source
        self.limits = limits
        self.retryAfter = retryAfter
        self.global = global
        self.scope = scope
    }

    /// True when no limit or `Retry-After` header matched. ``global`` and ``scope`` don't count.
    public var isEmpty: Bool { source.isEmpty }

    /// The first limit with the given kind, or nil.
    public func find(_ kind: Kind) -> Limit? { limits.first { $0.kind == kind } }

    /// How long to wait, measured from ``at``, before a retry is expected to succeed.
    /// `Retry-After` wins when present. Otherwise it is the latest reset among exhausted limits.
    /// Nil when the headers give no basis for a wait; fall back to your own backoff.
    ///
    /// Some APIs round remaining counts (Anthropic rounds token counts to the nearest thousand), so
    /// an exhausted bucket on a successful response is only a hint.
    public func waitFor() -> Duration? {
        if let retryAfter { return retryAfter }
        var wait: Duration?
        for l in limits {
            guard let reset = l.reset, l.isExhausted else { continue }
            let d = durationBetween(at, reset)
            if wait == nil || d > wait! { wait = d }
        }
        return wait
    }

    /// ``waitFor()`` for a response that was already rejected (429 or 503). When ``waitFor()`` has no
    /// answer it falls back to the earliest future reset among all limits: a server that refused the
    /// request without saying which bucket is empty (OpenAI often does this) will usually accept it
    /// again once the next bucket refills. Nil if no limit has a future reset.
    public func waitForRetry() -> Duration? { retryWait()?.wait }

    /// The retry wait, and whether the headers stated it (``waitFor()``) rather than it being
    /// guessed from the earliest reset.
    package func retryWait() -> (wait: Duration, stated: Bool)? {
        if let w = waitFor() { return (w, true) }
        var best: Duration?
        for l in limits {
            guard let reset = l.reset, reset > at else { continue }
            let d = durationBetween(at, reset)
            if best == nil || d < best! { best = d }
        }
        return best.map { ($0, false) }
    }

    public var description: String {
        let src = source.sorted().map(\.label).joined(separator: "|")
        return "RateLimitInfo(at: \(at), source: \(src), limits: \(limits), retryAfter: \(retryAfter.map { "\($0)" } ?? "nil"), global: \(global), scope: \(scope ?? "nil"))"
    }

    /// Parses rate limit headers from name and value pairs in wire order. Names are matched
    /// case-insensitively. For the unstructured headers the first non-empty value wins; `RateLimit`
    /// and `RateLimit-Policy` lines are all read.
    ///
    /// Clients and proxies may join repeated lines into one with `", "`, so `Retry-After: 5` sent
    /// twice can arrive as `5, 5`. Values of the other rate limit headers are split back at the commas
    /// (HTTP dates stay whole) and the first non-empty piece wins. `RateLimit-Limit` is a list and is
    /// read whole.
    ///
    /// - Parameters:
    ///   - headers: name and value pairs, one per header line.
    ///   - now: when the response was received; relative values are resolved against it.
    public static func parse(_ headers: some Sequence<(String, String)>, now: Date = Date()) -> RateLimitInfo {
        Parser.parse(headers, now: now)
    }

    /// Parses rate limit headers from a name to value dictionary, such as `allHeaderFields` after a
    /// cast. Names are matched case-insensitively. If the dictionary holds the same name under several
    /// spellings, the canonical spelling (`Retry-After`) wins, then the others in sorted order.
    ///
    /// A dictionary has one value per name, so clients such as `HTTPURLResponse` join repeated lines
    /// with `", "`. That is handled the same way as in the pairs form.
    public static func parse(_ headers: [String: String], now: Date = Date()) -> RateLimitInfo {
        parse(orderedEntries(headers).map { ($0.key, $0.value) }, now: now)
    }

    /// Parses rate limit headers from a name to values dictionary. Each value is read as its own line.
    public static func parse(_ headers: [String: [String]], now: Date = Date()) -> RateLimitInfo {
        parse(orderedEntries(headers).flatMap { e in e.value.map { (e.key, $0) } }, now: now)
    }

    private static func orderedEntries<V>(_ d: [String: V]) -> [(key: String, value: V)] {
        d.sorted { a, b in
            let ca = a.key == canonicalHeaderKey(a.key)
            let cb = b.key == canonicalHeaderKey(b.key)
            if ca != cb { return ca }
            return a.key.utf8.lexicographicallyPrecedes(b.key.utf8)
        }
    }
}

private let splitPrefixes = [
    "retry-after", "x-ratelimit-", "ratelimit-", "anthropic-", "x-rate-limit", "x-app-limit-", "x-user-limit-",
    "x-hubspot-ratelimit-", "x-shopify-shop-api-call-limit", "zendesk-ratelimit-",
]
private let dayNames: Set<Substring> = [
    "mon", "tue", "wed", "thu", "fri", "sat", "sun",
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
]

/// Splits a value that was joined from repeated header lines with `", "`, in order. A piece that is
/// only a day name is kept together with the next one, so `Wed, 21 Oct 2015 07:28:00 GMT` (and the
/// RFC 850 form) stays whole. `name` must be lower case. Only rate limit headers are split, and not
/// the lists (`ratelimit`, `ratelimit-policy`, `ratelimit-limit`).
func splitJoined(_ name: String, _ value: String) -> [Substring] {
    guard value.utf8.contains(0x2C), name != "ratelimit-limit", name != "ratelimit-policy",
          splitPrefixes.contains(where: name.hasPrefix)
    else { return [value[...]] }
    var parts = value.split(separator: ",", omittingEmptySubsequences: false)[...]
    var out = [Substring]()
    while let p = parts.popFirst() {
        if dayNames.contains(trimmed(p).lowercased()[...]), let next = parts.popFirst() {
            out.append(value[p.startIndex..<next.endIndex])
        } else {
            out.append(p)
        }
    }
    return out
}

/// Go's http.CanonicalHeaderKey for ASCII names: upper case at the start and after each `-`.
func canonicalHeaderKey(_ k: String) -> String {
    var out = [UInt8]()
    out.reserveCapacity(k.utf8.count)
    var upper = true
    for c in k.utf8 {
        if c > 0x7F || c == 0x20 { return k }
        var o = c
        if upper, c >= 0x61, c <= 0x7A { o = c - 32 }
        if !upper, c >= 0x41, c <= 0x5A { o = c + 32 }
        out.append(o)
        upper = c == 0x2D
    }
    return String(decoding: out, as: UTF8.self)
}
