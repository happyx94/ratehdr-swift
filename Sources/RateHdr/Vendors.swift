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
    // Two neighbors share the default family. Zendesk sends the account limit as a bare
    // x-rate-limit next to x-rate-limit-remaining; it is used as max when x-rate-limit-limit is
    // absent. Mapbox adds x-rate-limit-interval, the window in seconds.
    //
    // https://docs.x.com/x-api/fundamentals/rate-limits
    // https://developer.zendesk.com/documentation/api-basics/best-practices/best-practices-for-avoiding-rate-limiting
    // https://docs.mapbox.com/api/
    static func parseDashed(_ vals: [String: Substring], now: Date) -> [Limit] {
        var out = [Limit]()
        for f in dashedFamilies {
            let isDefault = f.name == "default"
            let lim = vals[f.prefix + "limit"] ?? (isDefault ? vals["x-rate-limit"] : nil)
            let rem = vals[f.prefix + "remaining"]
            let rst = vals[f.prefix + "reset"]
            if lim == nil && rem == nil && rst == nil { continue }
            var window = f.window
            if isDefault, let s = vals["x-rate-limit-interval"].flatMap(parseCount), s > 0, s < maxWindowSeconds {
                window = .seconds(s)
            }
            let l = Limit(
                name: f.name,
                kind: .requests,
                scheme: .xRateLimitDashed,
                max: lim.flatMap(parseCount),
                remaining: rem.flatMap(parseCount),
                reset: rst.flatMap { parseReset($0, now: now) },
                window: window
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

    // Zendesk's per-endpoint headers, zendesk-ratelimit-{name}: total=100; remaining=99;
    // resets=41. total is the allocation, remaining what is left and resets the seconds until it
    // refills. The name is the endpoint ("tickets-index", "tickets-update", "search-index"). Zendesk's account-wide limit arrives in x-rate-limit and the RateLimit-*
    // trio, read by the other parsers. A value joined from repeated lines was already split.
    //
    // https://developer.zendesk.com/documentation/api-basics/best-practices/best-practices-for-avoiding-rate-limiting
    // https://developer.zendesk.com/api-reference/ticketing/tickets/tickets/
    static func parseZendesk(_ vals: [(String, Substring)], now: Date) -> [Limit] {
        let p = "zendesk-ratelimit-"
        var out = [Limit]()
        for (k, v) in vals {
            guard k.hasPrefix(p) else { continue }
            let name = k.dropFirst(p.count)
            guard isLimitName(name) else { continue }
            var l = Limit(name: String(name), kind: .requests, scheme: .zendesk)
            for part in v.split(separator: ";") {
                guard let eq = part.firstIndex(of: "=") else { continue }
                let val = trimmed(part[part.index(after: eq)...])
                switch trimmed(part[..<eq]).lowercased() {
                case "total": l.max = parseCount(val)
                case "remaining": l.remaining = parseCount(val)
                case "resets":
                    if let d = parseSeconds(val) { l.reset = now.addingTimeInterval(seconds(d)) }
                default: break
                }
            }
            if l.max == nil && l.remaining == nil && l.reset == nil { continue }
            out.append(l)
        }
        return out
    }
}
