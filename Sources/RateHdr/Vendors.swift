#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

private let maxWindowMillis = Int64.max / 1_000_000

extension Parser {
    // x-ratelimit-{name}-{limit,remaining,reset}, where the bucket name comes before the field.
    // Linear sends requests, complexity and endpoint-requests buckets this way, with resets in Unix
    // milliseconds.
    //
    // Keys whose first part is limit, remaining, reset or used belong to the OpenAI form
    // (x-ratelimit-limit-requests) or the unsuffixed family, so they are left to those parsers. That
    // also keeps Mistral's x-ratelimit-limit-ocr-pages-minute out of here. Other APIs that put the
    // bucket name first are read the same way; resets go through the usual size heuristic.
    //
    // https://linear.app/developers/rate-limiting
    static func parseNamed(_ vals: [(String, Substring)], now: Date) -> [Limit] {
        var groups = [String: Triple]()
        var order = [String]()
        for (k, v) in vals {
            guard k.hasPrefix("x-ratelimit-") else { continue }
            let rest = k.dropFirst("x-ratelimit-".count)
            guard let dash = rest.lastIndex(of: "-"), dash > rest.startIndex else { continue }
            let name = rest[..<dash]
            let field = rest[rest.index(after: dash)...]
            guard fields.contains(field) else { continue }
            let first = name.prefix { $0 != "-" }
            if first == "limit" || first == "remaining" || first == "reset" || first == "used" { continue }
            if name == "over" { continue } // x-ratelimit-over-limit: yes (Fireworks), a flag, not a bucket
            let key = String(name)
            if groups[key] == nil { order.append(key) }
            groups[key, default: Triple()].set(field, v)
        }
        return buildLimits(order.map { ($0, groups[$0]!) }, scheme: .xRateLimitNamed, now: now)
    }

    private static let dashedFamilies: [(prefix: String, name: String, window: Duration?)] = [
        ("x-rate-limit-", "default", nil),
        ("x-app-limit-24hour-", "app-24hour", .seconds(86400)),
        ("x-user-limit-24hour-", "user-24hour", .seconds(86400)),
    ]

    // x-rate-limit-{limit,remaining,reset} and the X API's 24-hour families x-app-limit-24hour-*
    // and x-user-limit-24hour-*. X sends resets as Unix seconds; the size heuristic in parseReset
    // applies as for the other families.
    //
    // https://docs.x.com/x-api/fundamentals/rate-limits
    static func parseDashed(_ vals: [String: Substring], now: Date) -> [Limit] {
        var out = [Limit]()
        for f in dashedFamilies {
            let lim = vals[f.prefix + "limit"]
            let rem = vals[f.prefix + "remaining"]
            let rst = vals[f.prefix + "reset"]
            if lim == nil && rem == nil && rst == nil { continue }
            let l = Limit(
                name: f.name,
                kind: .requests,
                scheme: .xRateLimitDashed,
                max: lim.flatMap(parseCount),
                remaining: rem.flatMap(parseCount),
                reset: rst.flatMap { parseReset($0, now: now) },
                window: f.window
            )
            if l.max == nil && l.remaining == nil && l.reset == nil { continue }
            out.append(l)
        }
        return out
    }

    // HubSpot. The rolling window (x-hubspot-ratelimit-max, -remaining, -interval-milliseconds)
    // becomes the "interval" limit; x-hubspot-ratelimit-daily and -daily-remaining become "daily".
    // HubSpot sends no reset time for either, so reset stays nil and waitFor() ignores them. The
    // deprecated -secondly pair is skipped.
    //
    // https://developers.hubspot.com/docs/developer-tooling/platform/usage-guidelines
    static func parseHubSpot(_ vals: [String: Substring]) -> [Limit] {
        let p = "x-hubspot-ratelimit-"
        var out = [Limit]()
        let maxV = vals[p + "max"]
        let rem = vals[p + "remaining"]
        if maxV != nil || rem != nil {
            var l = Limit(
                name: "interval", kind: .requests, scheme: .hubSpot,
                max: maxV.flatMap(parseCount), remaining: rem.flatMap(parseCount)
            )
            if let ms = vals[p + "interval-milliseconds"].flatMap(parseCount), ms > 0, ms < maxWindowMillis {
                l.window = .milliseconds(ms)
            }
            if l.max != nil || l.remaining != nil { out.append(l) }
        }
        let day = vals[p + "daily"]
        let dayRem = vals[p + "daily-remaining"]
        if day != nil || dayRem != nil {
            let l = Limit(
                name: "daily", kind: .requests, scheme: .hubSpot,
                max: day.flatMap(parseCount), remaining: dayRem.flatMap(parseCount), window: .seconds(86400)
            )
            if l.max != nil || l.remaining != nil { out.append(l) }
        }
        return out
    }

    // Shopify's REST Admin API sends x-shopify-shop-api-call-limit as "used/size" for a leaky
    // bucket, such as "32/40". used and max come straight from it and remaining is the difference.
    // There is no reset time; the bucket drains at a rate that depends on the plan.
    //
    // https://shopify.dev/docs/api/admin-rest/usage/rate-limits
    static func parseShopify(_ vals: [String: Substring]) -> [Limit] {
        guard let v = vals["x-shopify-shop-api-call-limit"], let slash = v.firstIndex(of: "/") else { return [] }
        guard let used = parseCount(v[..<slash]), let size = parseCount(v[v.index(after: slash)...]), size > 0
        else { return [] }
        return [
            Limit(
                name: "default", kind: .requests, scheme: .shopify,
                max: size, remaining: Swift.max(0, size - used), used: used
            ),
        ]
    }
}
